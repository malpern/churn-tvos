package com.malpern.churn.tv

import java.net.Inet4Address
import java.net.NetworkInterface
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.serialization.Serializable
import okhttp3.Dispatcher
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.OkHttpClient
import okhttp3.Request

sealed interface Found {
    data class Server(val url: HttpUrl) : Found
    data object TooOld : Found
    data object Nothing : Found
}

/**
 * Finds Churn, so that nobody has to type with a remote: under its usual name on a tailnet, or on
 * its usual port on a computer in the same home. Only a server that says it is Churn counts.
 */
class Discovery(
    http: ChurnHttp,
    private val name: String = "http://churn",
    private val port: Int = PORT,
    private val neighbours: () -> List<String> = ::homeNetwork,
) {
    private val named = http.client.newBuilder().callTimeout(6, TimeUnit.SECONDS).build()
    private val scanning = OkHttpClient.Builder()
        .dispatcher(Dispatcher().apply { maxRequests = 64 })
        .connectTimeout(700, TimeUnit.MILLISECONDS).callTimeout(4, TimeUnit.SECONDS).build()

    suspend fun look(): Found = coroutineScope {
        val nearby = async { first(neighbours().mapNotNull { "http://$it:$port".toHttpUrlOrNull() }, scanning) }
        val tailnet = first(typed(name), named)
        if (tailnet is Found.Server) tailnet.also { nearby.cancel() } else better(tailnet, nearby.await())
    }

    suspend fun check(typed: String): Found = first(typed(typed), named)

    /** Asks them all at once; the earliest in the list that is Churn wins. */
    private suspend fun first(candidates: List<HttpUrl>, client: OkHttpClient): Found = coroutineScope {
        candidates.map { async { resolve(it, client) } }.awaitAll().fold(Found.Nothing, ::better)
    }

    private fun better(one: Found, other: Found) = when {
        one is Found.Server -> one
        other is Found.Server -> other
        one is Found.TooOld -> one
        else -> other
    }

    /** Follows any redirect, as a tailnet name has to its secure address, and asks what it leads to. */
    private suspend fun resolve(candidate: HttpUrl, client: OkHttpClient): Found = try {
        val landed = client.newCall(Request.Builder().url(candidate).build()).answer { it.request.url }
        val base = HttpUrl.Builder().scheme(landed.scheme).host(landed.host).port(landed.port).build()
        val meta = client.newCall(Request.Builder().url(base.api("meta")).build()).answer {
            if (it.isSuccessful) ChurnHttp.json.decodeFromString<Meta>(it.body!!.string()) else null
        }
        when {
            meta == null -> Found.Nothing
            1 in meta.api.versions && "device-pairing" in meta.features -> Found.Server(base)
            else -> Found.TooOld
        }
    } catch (error: CancellationException) {
        throw error
    } catch (_: Exception) {
        // No answer, or one that isn't Churn's.
        Found.Nothing
    }

    companion object {
        /** Churn's usual port. */
        const val PORT = 4000

        /** What someone may mean by what they typed: a browser's address, or only a name or number. */
        fun typed(text: String): List<HttpUrl> {
            val given = text.trim().trimEnd('/')
            if (given.isEmpty()) return emptyList()
            val addresses = when {
                "://" in given -> listOf(given)
                Regex(":\\d+").containsMatchIn(given) -> listOf("https://$given", "http://$given")
                else -> listOf("https://$given", "http://$given", "http://${given.substringBefore('/')}:$PORT")
            }
            return addresses.mapNotNull { it.toHttpUrlOrNull() }
                .map { HttpUrl.Builder().scheme(it.scheme).host(it.host).port(it.port).build() }.distinct()
        }

        /** The other addresses on this TV's home network, which has up to 254. */
        private fun homeNetwork(): List<String> = runCatching {
            NetworkInterface.getNetworkInterfaces().toList().filter { it.isUp && !it.isLoopback }
                .flatMap { it.inetAddresses.toList() }.filter { it is Inet4Address && it.isSiteLocalAddress }
                .flatMap { own ->
                    val network = own.hostAddress!!.substringBeforeLast('.')
                    (1..254).map { "$network.$it" } - own.hostAddress!!
                }.distinct()
        }.getOrDefault(emptyList())
    }
}

@Serializable
data class Meta(val api: Api, val features: List<String> = emptyList()) {
    @Serializable data class Api(val versions: List<Int>)
}

fun HttpUrl.api(path: String, vararg query: Pair<String, String>): HttpUrl =
    newBuilder().encodedPath("/").addPathSegments("api/v1/$path").apply { query.forEach { (name, value) -> addQueryParameter(name, value) } }.build()
