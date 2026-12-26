package com.malpern.churn.tv

import android.os.Build
import android.os.Bundle
import android.provider.Settings
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.LifecycleStartEffect
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.viewmodel.compose.viewModel
import androidx.lifecycle.viewmodel.initializer
import androidx.lifecycle.viewmodel.viewModelFactory
import androidx.tv.material3.LocalContentColor
import androidx.tv.material3.MaterialTheme
import androidx.tv.material3.Text
import androidx.tv.material3.darkColorScheme
import kotlinx.coroutines.delay

/** Churn's colours: the wordmark's peach on a warm near-black. */
object Palette {
    val peach = Color(0xFFFFE0C2)
    val night = Color(0xFF111111)
}

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Made-up titles, to look at the app without a server: `am start … --ez demo true`.
        if (BuildConfig.DEBUG && intent.getBooleanExtra("demo", false)) {
            val demo = AppModel(DemoChurn(), lifecycleScope)
            return setContent { Look { Library(demo) } }
        }
        val http = (application as ChurnApp).http
        setContent {
            App(viewModel(factory = viewModelFactory {
                initializer { Connecting(http, SavedAccount(applicationContext), Discovery(http), deviceName(), KeptOnTv(applicationContext)) }
            }))
        }
    }

    /** What its owner called it, as "Living Room Fire TV". */
    private fun deviceName(): String =
        Settings.Global.getString(contentResolver, Settings.Global.DEVICE_NAME)?.takeIf { it.isNotBlank() } ?: Build.MODEL
}

@Composable
fun App(connecting: Connecting) = Look {
    val stage = connecting.stage
    if (stage is Stage.Ready) key(stage.model) { Library(stage.model) } else ConnectScreen(stage, connecting)
}

/** Churn's colours, and its dark background. */
@Composable
fun Look(content: @Composable () -> Unit) {
    MaterialTheme(colorScheme = darkColorScheme(primary = Palette.peach, background = Palette.night, surface = Palette.night)) {
        CompositionLocalProvider(LocalContentColor provides Color.White) {
            Box(Modifier.fillMaxSize().background(Palette.night)) { content() }
        }
    }
}

private val ARROWS = setOf(Key.DirectionUp, Key.DirectionDown, Key.DirectionLeft, Key.DirectionRight)

@Composable
fun Library(model: AppModel) {
    // What was watched on another device since shows on coming back.
    LifecycleStartEffect(model) {
        if (model.home != null && model.playing == null) model.refresh()
        onStopOrDispose { }
    }
    // Home isn't kept behind the film, which needs the memory; its place in the rows is.
    val places = rememberSaveableStateHolder()
    val playing = model.playing
    val refused = model.refused
    val home = model.home
    var signingOut by remember { mutableStateOf(false) }
    when {
        // Everything on the screen belongs to one player, so the same film converted starts it afresh.
        playing != null -> key(playing) { PlayerScreen(playing, model) }
        refused != null -> {
            BackHandler { model.dismissRefusal() }
            Message(stringResource(R.string.cannot_play, refused.title), refused.said ?: stringResource(R.string.cannot_play_detail),
                Choice(stringResource(R.string.ok)) { model.dismissRefusal() })
        }
        signingOut -> {
            BackHandler { signingOut = false }
            Message(stringResource(R.string.sign_out_question), stringResource(R.string.sign_out_detail),
                Choice(stringResource(R.string.cancel)) { signingOut = false }, Choice(stringResource(R.string.sign_out)) { model.signOut() })
        }
        home != null && home.isEmpty -> Message(stringResource(R.string.empty_library), stringResource(R.string.empty_library_detail),
            Choice(stringResource(R.string.look_again)) { model.refresh() }, Choice(stringResource(R.string.sign_out)) { signingOut = true })
        home != null -> {
            val page = model.pages.lastOrNull()
            if (page != null) BackHandler {
                model.back()
                places.removeState(page.key)
            }
            Box(Modifier.fillMaxSize().onPreviewKeyEvent {
                if (it.type == KeyEventType.KeyDown && it.key in ARROWS) model.presses++
                false
            }) { places.SaveableStateProvider(page?.key ?: HOME) {
                when (page) {
                    null -> HomeScreen(home, model) { signingOut = true }
                    is Page.Title -> TitleScreen(page.item, model)
                    Page.Search -> SearchScreen(home, model)
                }
            } }
        }
        model.problem != null -> Message(stringResource(R.string.cannot_reach),
            (model.problem as? ChurnProblem.Refused)?.said ?: stringResource(R.string.cannot_reach_detail),
            Choice(stringResource(R.string.try_again)) { model.refresh() }, Choice(stringResource(R.string.sign_out)) { signingOut = true })
        else -> Loading()
    }
}

/** Says so only when there is a wait. */
@Composable
private fun Loading() {
    var slow by remember { mutableStateOf(false) }
    LaunchedEffect(Unit) {
        delay(700)
        slow = true
    }
    if (slow) Box(Modifier.fillMaxSize(), Alignment.Center) { Text(stringResource(R.string.loading), fontSize = 18.sp, color = Color.White.copy(alpha = 0.7f)) }
}
