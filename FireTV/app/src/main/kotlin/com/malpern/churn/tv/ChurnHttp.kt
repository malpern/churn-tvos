package com.malpern.churn.tv

import java.io.IOException
import java.util.concurrent.TimeUnit
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.serialization.Serializable
import kotlinx.serialization.SerializationException
import kotlinx.serialization.json.Json
import okhttp3.Call
import okhttp3.Callback
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.Interceptor
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response

/** Who this TV is signed in as, and where. */
@Serializable
data class Account(val server: String, val token: String, val person: String = "")

/** Why Churn didn't do what was asked. */
sealed class ChurnProblem(message: String) : Exception(message) {
    /** The token no longer works: someone signed this TV out. */
    class SignedOut : ChurnProblem("signed out")
    class Unreachable(cause: Exception) : ChurnProblem(cause.message ?: "unreachable")

    /** The answer wasn't one this app understands. */
    class Unreadable(cause: Exception? = null) : ChurnProblem(cause?.message ?: "unreadable")

    /** Churn's own words for what went wrong, when it gave any. */
    class Refused(val status: Int, val said: String?) : ChurnProblem(said ?: "HTTP $status")
}

/**
 * The app's one way out: the API, pictures and films all go through [client]. It adds the token to
 * requests for the signed-in server, and to no other.
 */
class ChurnHttp {
    @Volatile var account: Account? = null

    val client: OkHttpClient = OkHttpClient.Builder()
        .connectTimeout(10, TimeUnit.SECONDS)
        // Churn may be starting to convert a film.
        .readTimeout(60, TimeUnit.SECONDS)
        .addInterceptor(Interceptor { chain -> chain.proceed(signed(chain.request())) })
        .build()

    // OkHttp drops this header itself if a redirect leads to another host.
    private fun signed(request: Request): Request {
        val account = account ?: return request
        val server = account.server.toHttpUrlOrNull() ?: return request
        if (!request.url.sameServer(server)) return request
        return request.newBuilder().header("Authorization", "Bearer ${account.token}").build()
    }

    suspend inline fun <reified T> get(url: HttpUrl, headers: Map<String, String> = emptyMap()): T =
        read(text(Request.Builder().url(url).apply { headers.forEach { (name, value) -> header(name, value) } }.build()))

    inline fun <reified T> read(answer: String): T = try {
        json.decodeFromString(answer)
    } catch (error: SerializationException) {
        throw ChurnProblem.Unreadable(error)
    }

    suspend inline fun <reified B> post(url: HttpUrl, body: B): String =
        text(Request.Builder().url(url).post(json.encodeToString(body).toRequestBody(JSON)).build())

    suspend fun text(request: Request): String {
        val (status, body) = try {
            client.newCall(request).answer { it.code to it.body?.string().orEmpty() }
        } catch (error: IOException) {
            throw ChurnProblem.Unreachable(error)
        }
        if (status in 200..299) return body
        if (status == 401 && request.url.sameServer(account?.server?.toHttpUrlOrNull())) throw ChurnProblem.SignedOut()
        throw ChurnProblem.Refused(status, runCatching { json.decodeFromString<Refusal>(body).error.message }.getOrNull())
    }

    @Serializable private data class Refusal(val error: Detail) {
        @Serializable data class Detail(val message: String? = null)
    }

    companion object {
        val JSON = "application/json".toMediaType()
        val json = Json {
            ignoreUnknownKeys = true
            // A newer Churn may use words this app doesn't know.
            coerceInputValues = true
            explicitNulls = false
        }
    }
}

fun HttpUrl.sameServer(other: HttpUrl?) = other != null && scheme == other.scheme && host == other.host && port == other.port

/** Makes the call off the main thread and closes the answer once [read]. Cancelling cancels the call. */
suspend fun <T> Call.answer(read: (Response) -> T): T = suspendCancellableCoroutine { waiting ->
    waiting.invokeOnCancellation { cancel() }
    enqueue(object : Callback {
        override fun onFailure(call: Call, e: IOException) {
            if (waiting.isActive) waiting.resumeWithException(e)
        }

        override fun onResponse(call: Call, response: Response) {
            val result = runCatching { response.use(read) }
            if (waiting.isActive) result.fold(waiting::resume, waiting::resumeWithException)
        }
    })
}
