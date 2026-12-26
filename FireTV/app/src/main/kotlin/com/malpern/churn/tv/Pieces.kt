package com.malpern.churn.tv

import androidx.compose.animation.Crossfade
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.BringIntoViewSpec
import androidx.compose.foundation.gestures.LocalBringIntoViewSpec
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.tv.material3.Border
import androidx.tv.material3.ClickableSurfaceDefaults
import androidx.tv.material3.Surface
import androidx.tv.material3.Text
import coil3.compose.AsyncImage
import kotlinx.coroutines.delay

/** The screen is 960 by 540 dp: half of the Apple TV app's points. */
val EDGE = 40.dp
val GAP = 20.dp
val QUIET = Color.White.copy(alpha = 0.7f)

/**
 * Which card on a page has the focus. Coming back to a page returns to the card last used on it, or to
 * [first] when that has gone, as a film watched to its end does from Continue watching.
 */
class PageFocus(private val model: AppModel, private val page: String, private val first: String?) {
    internal val requester = FocusRequester()
    val pressesBefore = model.presses
    var landed = false
        private set
    var start by mutableStateOf(model.lastFocus[page] ?: first)
        private set

    /** Android gives focus to the first button by itself as a page appears. That isn't landing. */
    fun landedOn(key: String) {
        if (key == start) landed = true
        if (landed) model.lastFocus[page] = key
    }

    /** What it is for may take a moment to be laid out, or to arrive from Churn. */
    suspend fun land() {
        var tries = 0
        while (!landed) {
            runCatching { requester.requestFocus() }
            delay(if (tries < 20) 50 else 200)
            if (++tries == 20) start = first
        }
    }

    /** Someone has moved, so the page leaves the focus to them. */
    fun moved() {
        landed = true
    }
}

/** A card or button that [focus] can come back to. */
fun Modifier.card(focus: PageFocus, key: String, onFocus: () -> Unit = {}): Modifier = this
    .testTag(key)
    .onFocusChanged {
        if (it.isFocused) {
            focus.landedOn(key)
            onFocus()
        }
    }
    .then(if (key == focus.start) Modifier.focusRequester(focus.requester) else Modifier)

@Composable
fun rememberPageFocus(model: AppModel, page: String, first: String?): PageFocus {
    val focus = remember { PageFocus(model, page, first) }
    LaunchedEffect(focus, model.presses) { if (model.presses != focus.pressesBefore) focus.moved() }
    LaunchedEffect(focus) { focus.land() }
    return focus
}

/** Moves a page or row only as far as it must to show the card in focus, with this much room around it. */
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun KeepInView(before: Dp, after: Dp, content: @Composable () -> Unit) {
    val spec = with(LocalDensity.current) {
        remember(this) {
            object : BringIntoViewSpec {
                override fun calculateScrollDistance(offset: Float, size: Float, containerSize: Float): Float = when {
                    offset < before.toPx() -> offset - before.toPx()
                    offset + size + after.toPx() > containerSize -> offset + size + after.toPx() - containerSize
                    else -> 0f
                }
            }
        }
    }
    CompositionLocalProvider(LocalBringIntoViewSpec provides spec, content)
}

/** The app's button: solid white in focus, so there is no doubt where the remote is. */
@Composable
fun Pill(label: String, modifier: Modifier = Modifier, onClick: () -> Unit) = Pill(label, modifier, quiet = false, onClick)

/** A [quiet] one is only words until it is in focus. */
@Composable
fun Pill(label: String, modifier: Modifier, quiet: Boolean, onClick: () -> Unit) {
    Pressable(onClick, modifier, RoundedCornerShape(50), scale = 1.05f, { if (it) Color.White else Color.White.copy(alpha = if (quiet) 0f else 0.2f) }) { focused ->
        Text(label, Modifier.padding(horizontal = 20.dp, vertical = 10.dp), if (focused) Color.Black else Color.White,
            fontSize = 16.sp, fontWeight = FontWeight.Medium)
    }
}

/**
 * Something to press, that looks different in focus. It keeps track of focus itself: the library's
 * surface misses focus that arrives as it appears, as when what had it before is taken away.
 */
@Composable
fun Pressable(
    onClick: () -> Unit, modifier: Modifier, shape: Shape, scale: Float, color: (Boolean) -> Color,
    edge: Border = Border.None, content: @Composable BoxScope.(Boolean) -> Unit,
) {
    var focused by remember { mutableStateOf(false) }
    val fill = color(focused)
    val size = if (focused) scale else 1f
    val border = if (focused) edge else Border.None
    Surface(
        onClick,
        modifier.onFocusChanged { focused = it.isFocused },
        shape = ClickableSurfaceDefaults.shape(shape),
        colors = ClickableSurfaceDefaults.colors(containerColor = fill, focusedContainerColor = fill, pressedContainerColor = fill),
        scale = ClickableSurfaceDefaults.scale(scale = size, focusedScale = size),
        border = ClickableSurfaceDefaults.border(border = border, focusedBorder = border),
    ) { content(focused) }
}

@Composable
fun PosterCard(item: LibraryItem, modifier: Modifier, onPlay: () -> Unit) {
    Column(Modifier.width(130.dp)) {
        Art(item.poster, item.name, 130.dp, 195.dp, modifier, onPlay)
        CardTitle(item.name)
    }
}

@Composable
fun CardTitle(title: String) {
    Text(title, Modifier.padding(top = 10.dp), fontSize = 13.sp, lineHeight = 16.sp, maxLines = 2, overflow = TextOverflow.Ellipsis)
}

/** A picture to press. In focus it grows a little and gets a white edge, clear against any picture. */
@Composable
fun Art(
    url: String?, name: String, width: Dp, height: Dp, modifier: Modifier, onClick: () -> Unit,
    over: @Composable BoxScope.() -> Unit = {},
) {
    val shape = RoundedCornerShape(6.dp)
    Pressable(
        onClick, modifier.size(width, height).semantics { contentDescription = name }, shape, scale = 1.06f,
        { Color(0xFF2A2624) }, edge = Border(BorderStroke(3.dp, Color.White), shape = shape),
    ) {
        AsyncImage(url, null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
        over()
    }
}

@Composable
fun episodeLine(episode: Episode) =
    stringResource(R.string.episode, episode.season, episode.number) + " · " + episode.name

/** The picture behind the page. It waits for focus to settle, so moving along a row loads no pictures it won't show. */
@Composable
fun PageBackdrop(art: String?, dimmed: Boolean) {
    var settled by remember { mutableStateOf(art) }
    LaunchedEffect(art) {
        delay(350)
        settled = art
    }
    val dim by animateFloatAsState(if (dimmed) 0.45f else 0f, tween(600), label = "dim")
    Box(Modifier.fillMaxSize()) {
        Crossfade(settled, animationSpec = tween(600), label = "backdrop") { url ->
            if (url != null) AsyncImage(url, null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop) else Spacer(Modifier.fillMaxSize())
        }
        // Darker where the words are: the left, and towards the bottom.
        Spacer(Modifier.fillMaxSize().drawWithCache {
            val left = Brush.horizontalGradient(listOf(Color.Black.copy(alpha = 0.85f), Color.Black.copy(alpha = 0.4f), Color.Transparent))
            val bottom = Brush.verticalGradient(0.5f to Color.Transparent, 1f to Color.Black.copy(alpha = 0.9f))
            onDrawBehind {
                drawRect(left)
                drawRect(bottom)
                drawRect(Color.Black, alpha = dim)
            }
        })
    }
}

/** How much has been watched, along the bottom of a still. */
@Composable
fun BoxScope.Progress(part: Float) {
    Box(Modifier.align(Alignment.BottomStart).padding(8.dp).fillMaxWidth().height(4.dp)
        .clip(RoundedCornerShape(50)).background(Color.White.copy(alpha = 0.4f))) {
        Box(Modifier.fillMaxWidth(part).height(4.dp).background(Color.White))
    }
}
