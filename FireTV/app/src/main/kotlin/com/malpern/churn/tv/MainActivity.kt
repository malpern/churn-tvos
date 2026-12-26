package com.malpern.churn.tv

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.lifecycle.viewmodel.compose.viewModel
import androidx.lifecycle.viewmodel.initializer
import androidx.lifecycle.viewmodel.viewModelFactory
import androidx.tv.material3.LocalContentColor
import androidx.tv.material3.MaterialTheme
import androidx.tv.material3.darkColorScheme
import coil3.ImageLoader
import coil3.SingletonImageLoader
import coil3.memory.MemoryCache
import coil3.request.allowRgb565

/** Churn's colours: the wordmark's peach on a warm near-black. */
object Palette {
    val peach = Color(0xFFFFE0C2)
    val night = Color(0xFF111111)
}

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        SingletonImageLoader.setSafe { context ->
            // The oldest stick has 1.5 GB for everything, so pictures get a small share of it.
            ImageLoader.Builder(context).allowRgb565(true)
                .memoryCache { MemoryCache.Builder().maxSizePercent(context, 0.15).build() }.build()
        }
        setContent {
            App(viewModel(factory = viewModelFactory { initializer { AppModel(DemoChurn()) } }))
        }
    }
}

@Composable
fun App(model: AppModel) {
    MaterialTheme(colorScheme = darkColorScheme(primary = Palette.peach, background = Palette.night, surface = Palette.night)) {
        CompositionLocalProvider(LocalContentColor provides Color.White) {
            Box(Modifier.fillMaxSize().background(Palette.night)) {
                // Home isn't kept behind the film, which needs the memory; its place in the rows is.
                val places = rememberSaveableStateHolder()
                val playing = model.playing
                if (playing != null) {
                    PlayerScreen(playing, onStop = model::stopped)
                } else {
                    places.SaveableStateProvider("home") { model.home?.let { HomeScreen(it, model) } }
                }
            }
        }
    }
}
