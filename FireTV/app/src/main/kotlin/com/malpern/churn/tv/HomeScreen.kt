package com.malpern.churn.tv

import androidx.compose.animation.Crossfade
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.BringIntoViewSpec
import androidx.compose.foundation.gestures.LocalBringIntoViewSpec
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.focusRestorer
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
import androidx.compose.ui.semantics.stateDescription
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
import kotlinx.coroutines.launch

/** The screen is 960 by 540 dp: half of the Apple TV app's points. */
private val EDGE = 40.dp
private val GAP = 20.dp

/** Watching first: what's in progress, at the top, with Resume focused. */
@Composable
fun HomeScreen(home: Home, model: AppModel, onSignOut: () -> Unit) {
    // The picture behind the page: the hero's, or that of the card in focus.
    var shelfArt by remember { mutableStateOf<String?>(null) }
    val start = remember { FocusRequester() }
    val startAt = remember {
        val first = home.library.firstOrNull { it.isMovie } ?: home.library.firstOrNull()
        model.lastFocus ?: if (home.hero != null) HERO else first?.let { (if (it.isMovie) "movies/" else "shows/") + it.id }
    }

    fun Modifier.card(key: String, art: String?): Modifier = this
        .testTag(key)
        .onFocusChanged {
            if (it.isFocused) {
                model.lastFocus = key
                shelfArt = art
            }
        }
        .then(if (key == startAt) Modifier.focusRequester(start) else Modifier)

    LaunchedEffect(Unit) {
        // The row it is in may take a moment to be laid out.
        repeat(20) {
            if (runCatching { start.requestFocus() }.isSuccess) return@LaunchedEffect
            delay(50)
        }
    }

    PageBackdrop(shelfArt ?: home.hero?.backdrop, dimmed = shelfArt != null)
    val page = rememberLazyListState()
    val scope = rememberCoroutineScope()
    // Room for a row's title above a card, and its own below.
    KeepInView(before = 64.dp, after = 72.dp) { LazyColumn(
        Modifier.fillMaxSize(), page,
        contentPadding = PaddingValues(bottom = 40.dp),
        verticalArrangement = Arrangement.spacedBy(28.dp),
    ) {
        home.hero?.let { hero ->
            item(HERO) {
                // Back at the top, show all of it and not only the button.
                val whole = Modifier.onFocusChanged { if (it.isFocused) scope.launch { page.animateScrollToItem(0) } }
                Hero(hero, Modifier.card(HERO, null).then(whole)) { model.play(hero.id, hero.title) }
            }
        }
        shelf("continue", home.inProgress, { it.id }, { stringResource(R.string.continue_watching) }) { item, key ->
            StillCard(item, Modifier.card(key, item.backdrop)) { model.play(item.id, item.title) }
        }
        shelf("next", home.upNext, { it.id }, { stringResource(R.string.up_next) }) { item, key ->
            StillCard(item, Modifier.card(key, item.backdrop)) { model.play(item.id, item.title) }
        }
        shelf("movies", home.movies, { it.id }, { stringResource(R.string.movies) }) { item, key ->
            PosterCard(item, Modifier.card(key, item.backdrop)) { model.play(item.id, item.name) }
        }
        shelf("shows", home.shows, { it.id }, { stringResource(R.string.shows) }) { item, key ->
            PosterCard(item, Modifier.card(key, item.backdrop)) { model.play(item.id, item.name) }
        }
        model.signedIn?.let { signedIn ->
            item("account") {
                Row(Modifier.padding(horizontal = EDGE), Arrangement.spacedBy(16.dp), Alignment.CenterVertically) {
                    Pill(stringResource(R.string.sign_out), Modifier.card("account", null), onSignOut)
                    val (server, person) = signedIn
                    Text(if (person.isEmpty()) stringResource(R.string.signed_in, server) else stringResource(R.string.signed_in_as, server, person),
                        fontSize = 13.sp, color = Color.White.copy(alpha = 0.7f))
                }
            }
        }
    } }
}

/** Moves a page or row only as far as it must to show the card in focus, with this much room around it. */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun KeepInView(before: Dp, after: Dp, content: @Composable () -> Unit) {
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

const val HERO = "hero"

/** A titled row. Coming back to it returns to the card last used in it. */
private fun <T> LazyListScope.shelf(
    name: String,
    items: List<T>,
    id: (T) -> String,
    title: @Composable () -> String,
    card: @Composable (T, String) -> Unit,
) {
    if (items.isEmpty()) return
    item(name) {
        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Text(title(), Modifier.padding(start = EDGE), fontSize = 19.sp, fontWeight = FontWeight.SemiBold)
            // Part of the next card stays in sight, to show there is more.
            KeepInView(before = 100.dp, after = 100.dp) { LazyRow(
                Modifier.focusRestorer(),
                // The extra room above and below is for a card growing in focus.
                contentPadding = PaddingValues(horizontal = EDGE, vertical = 8.dp),
                horizontalArrangement = Arrangement.spacedBy(GAP),
            ) {
                items(items, key = id) { card(it, "$name/${id(it)}") }
            } }
        }
    }
}

/** The most recent thing in progress, over its picture. */
@Composable
private fun Hero(item: WatchingItem, modifier: Modifier, onPlay: () -> Unit) {
    Column(Modifier.fillMaxWidth().height(330.dp).padding(start = EDGE), Arrangement.spacedBy(8.dp, Alignment.Bottom)) {
        Text(item.title, fontSize = 34.sp, fontWeight = FontWeight.Bold, maxLines = 1, overflow = TextOverflow.Ellipsis)
        item.episode?.let { Text(episodeLine(it), fontSize = 17.sp) }
        val label = if (item.isUpNext) stringResource(R.string.play) else stringResource(R.string.resume_from, clock(item.position))
        Pill("▶  $label", modifier.padding(top = 4.dp).semantics { contentDescription = label }, onPlay)
    }
}

/** The app's button: solid white in focus, so there is no doubt where the remote is. */
@Composable
fun Pill(label: String, modifier: Modifier = Modifier, onClick: () -> Unit) {
    Pressable(onClick, modifier, RoundedCornerShape(50), scale = 1.05f, { if (it) Color.White else Color.White.copy(alpha = 0.2f) }) { focused ->
        Text(label, Modifier.padding(horizontal = 20.dp, vertical = 10.dp), if (focused) Color.Black else Color.White,
            fontSize = 16.sp, fontWeight = FontWeight.Medium)
    }
}

/**
 * Something to press, that looks different in focus. It keeps track of focus itself: the library's
 * surface misses focus that arrives as it appears, as when what had it before is taken away.
 */
@Composable
private fun Pressable(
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

/** A wide still with a progress bar; plays straight away. */
@Composable
private fun StillCard(item: WatchingItem, modifier: Modifier, onPlay: () -> Unit) {
    val watched = stringResource(R.string.watched, (item.progress * 100).toInt())
    Column(Modifier.width(200.dp)) {
        Art(item.still, listOfNotNull(item.title, item.episode?.name).joinToString(", "), 200.dp, 112.dp,
            modifier.semantics { if (!item.isUpNext) stateDescription = watched }, onPlay) {
            if (!item.isUpNext) {
                Box(Modifier.align(Alignment.BottomStart).padding(8.dp).fillMaxWidth().height(4.dp)
                    .clip(RoundedCornerShape(50)).background(Color.White.copy(alpha = 0.4f))) {
                    Box(Modifier.fillMaxWidth(item.progress).height(4.dp).background(Color.White))
                }
            }
        }
        CardTitle(item.title)
        item.episode?.let { Text(episodeLine(it), fontSize = 12.sp, color = Color.White.copy(alpha = 0.7f), maxLines = 1) }
    }
}

@Composable
private fun PosterCard(item: LibraryItem, modifier: Modifier, onPlay: () -> Unit) {
    Column(Modifier.width(130.dp)) {
        Art(item.poster, item.name, 130.dp, 195.dp, modifier, onPlay)
        CardTitle(item.name)
    }
}

@Composable
private fun CardTitle(title: String) {
    Text(title, Modifier.padding(top = 10.dp), fontSize = 13.sp, lineHeight = 16.sp, maxLines = 2, overflow = TextOverflow.Ellipsis)
}

/** A picture to press. In focus it grows a little and gets a white edge, clear against any picture. */
@Composable
private fun Art(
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
private fun episodeLine(episode: Episode) =
    stringResource(R.string.episode, episode.season, episode.number) + " · " + episode.name

/** The picture behind the page. It waits for focus to settle, so moving along a row loads no pictures it won't show. */
@Composable
private fun PageBackdrop(art: String?, dimmed: Boolean) {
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
