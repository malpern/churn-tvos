package com.malpern.churn.tv

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.focusRestorer
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.tv.material3.Text
import kotlin.time.Duration
import kotlinx.coroutines.launch

/** A film or show: its picture, a few facts, and Play in focus. A show has its seasons and episodes below. */
@Composable
fun TitleScreen(item: LibraryItem, model: AppModel) {
    LaunchedEffect(item.id, model.readings) { model.read(item) }
    var below by remember { mutableStateOf(false) }
    val focus = rememberPageFocus(model, Page.Title(item).key, PLAY)
    PageBackdrop(item.backdrop, dimmed = below)
    val page = rememberLazyListState()
    val scope = rememberCoroutineScope()
    fun action(key: String) = Modifier.card(focus, key) {
        below = false
        scope.launch { page.animateScrollToItem(0) }
    }
    // Room for the seasons above the episodes, so they can be seen together.
    KeepInView(before = 110.dp, after = 100.dp) {
        LazyColumn(Modifier.fillMaxSize(), page, contentPadding = PaddingValues(bottom = 40.dp), verticalArrangement = Arrangement.spacedBy(28.dp)) {
            item("about") {
                About(item) { if (item.isMovie) FilmActions(item, model, ::action) else ShowActions(item, model, ::action) }
            }
            if (!item.isMovie) item("seasons") {
                val show = model.shows[item.id]
                if (show != null) Seasons(show, model.watching(item), model) { key -> Modifier.card(focus, key) { below = true } }
                else if (model.showProblem == item.id) {
                    Row(Modifier.padding(horizontal = EDGE), Arrangement.spacedBy(16.dp), Alignment.CenterVertically) {
                        Pill(stringResource(R.string.try_again), action(PLAY)) { scope.launch { model.read(item) } }
                        Text(stringResource(R.string.cannot_reach), fontSize = 14.sp, color = QUIET)
                    }
                }
            }
        }
    }
}

const val PLAY = "play"

@Composable
private fun About(item: LibraryItem, actions: @Composable () -> Unit) {
    val runtime = item.runtime.takeIf { item.isMovie && it > Duration.ZERO }?.toComponents { hours, minutes, _, _ ->
        if (hours > 0) stringResource(R.string.hours, hours.toInt(), minutes) else stringResource(R.string.minutes, minutes)
    }
    val facts = listOfNotNull(item.year?.toString(), runtime, item.rating).joinToString(" · ")
    Column(Modifier.fillMaxWidth().heightIn(min = if (item.isMovie) 480.dp else 340.dp).padding(start = EDGE, top = 60.dp), Arrangement.spacedBy(8.dp, Alignment.Bottom)) {
        Text(item.name, Modifier.width(640.dp), fontSize = 34.sp, lineHeight = 38.sp, fontWeight = FontWeight.Bold, maxLines = 2, overflow = TextOverflow.Ellipsis)
        if (facts.isNotEmpty()) Text(facts, fontSize = 14.sp, color = QUIET)
        item.overview?.let { Text(it, Modifier.width(560.dp), fontSize = 15.sp, lineHeight = 21.sp, maxLines = 4, overflow = TextOverflow.Ellipsis) }
        Row(Modifier.padding(top = 6.dp), Arrangement.spacedBy(12.dp)) { actions() }
    }
}

@Composable
private fun FilmActions(item: LibraryItem, model: AppModel, action: (String) -> Modifier) {
    val at = model.watching(item)?.position
    if (at != null) {
        Pill("▶  " + stringResource(R.string.resume_from, clock(at)), action(PLAY)) { model.play(item.id, item.name) }
        Pill(stringResource(R.string.from_beginning), action("beginning")) { model.play(item.id, item.name, Duration.ZERO) }
    } else {
        Pill("▶  " + stringResource(R.string.play), action(PLAY)) { model.play(item.id, item.name) }
    }
    val tracks = model.commentaries[item.id].orEmpty()
    tracks.forEach { track ->
        val label = if (tracks.size == 1) stringResource(R.string.commentary) else track.label
        Pill(label, action("commentary/${track.index}")) { model.play(item.id, item.name, sound = track.index) }
    }
}

@Composable
private fun ShowActions(item: LibraryItem, model: AppModel, action: (String) -> Modifier) {
    val watching = model.watching(item)
    val first = model.shows[item.id]?.first
    if (watching?.episode != null) {
        val which = stringResource(R.string.episode, watching.episode.season, watching.episode.number)
        val label = stringResource(if (watching.isUpNext) R.string.play_which else R.string.resume_which, which)
        Pill("▶  $label", action(PLAY)) { model.play(watching.id, watching.episode.name) }
    } else if (first?.itemId != null) {
        val which = stringResource(R.string.episode, first.season, first.number)
        Pill("▶  " + stringResource(R.string.play_which, which), action(PLAY)) { model.play(first.itemId, first.title) }
    }
}

/** Moving along the seasons changes the episodes below. Going down lands on the one to watch next. */
@Composable
private fun Seasons(show: ShowDetail, watching: WatchingItem?, model: AppModel, card: (String) -> Modifier) {
    val seasons = show.shownSeasons
    var chosen by rememberSaveable { mutableStateOf(show.startingSeason(watching?.episode?.season)) }
    val tab = remember { FocusRequester() }
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        if (seasons.size == 1) {
            Text(seasons.single().name, Modifier.padding(start = EDGE), fontSize = 19.sp, fontWeight = FontWeight.SemiBold)
        } else KeepInView(before = 100.dp, after = 100.dp) {
            LazyRow(
                Modifier.focusRestorer(tab), rememberLazyListState(seasons.indexOfFirst { it.number == chosen }.coerceAtLeast(0)),
                contentPadding = PaddingValues(horizontal = EDGE), horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                items(seasons, key = { it.number }) { season ->
                    val here = season.number == chosen
                    Pill(
                        season.name,
                        card("season/${season.number}").onFocusChanged { if (it.isFocused) chosen = season.number }
                            .then(if (here) Modifier.focusRequester(tab) else Modifier).semantics { selected = here },
                        quiet = !here,
                    ) {}
                }
            }
        }
        key(chosen) {
            val episodes = show.episodesIn(chosen)
            val start = remember { episodes.startingAt(watching?.id)?.key }
            val next = remember { FocusRequester() }
            KeepInView(before = 100.dp, after = 100.dp) {
                LazyRow(
                    Modifier.focusRestorer(next), rememberLazyListState(episodes.indexOfFirst { it.key == start }.coerceAtLeast(0)),
                    contentPadding = PaddingValues(horizontal = EDGE, vertical = 8.dp), horizontalArrangement = Arrangement.spacedBy(GAP),
                ) {
                    items(episodes, key = { it.key }) { episode ->
                        EpisodeCard(episode, card("episode/${episode.key}").then(if (episode.key == start) Modifier.focusRequester(next) else Modifier)) {
                            episode.itemId?.let { model.play(it, episode.title) }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun EpisodeCard(episode: ShowEpisode, modifier: Modifier, onPlay: () -> Unit) {
    val state = when {
        !episode.playable -> stringResource(R.string.not_here)
        episode.played -> stringResource(R.string.seen)
        else -> episode.minutes?.let { stringResource(R.string.minutes, it) }
    }
    val name = "${episode.number}. ${episode.title}"
    Column(Modifier.width(200.dp).alpha(if (episode.playable) 1f else 0.5f)) {
        Art(episode.still, name, 200.dp, 112.dp, modifier.semantics { state?.let { stateDescription = it } }, onPlay) {
            if (episode.progress > 0f && !episode.played) Progress(episode.progress)
        }
        CardTitle(name)
        state?.let { Text(it, fontSize = 12.sp, color = QUIET) }
    }
}
