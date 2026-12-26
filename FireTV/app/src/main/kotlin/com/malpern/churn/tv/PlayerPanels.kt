package com.malpern.churn.tv

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.tv.material3.Text
import kotlinx.coroutines.delay

/** Looks in focus because OK presses it; the arrows go on moving the film. */
@Composable
fun SkipButton(label: String, modifier: Modifier, barShown: Boolean) {
    Text(
        label,
        modifier.padding(end = 40.dp, bottom = if (barShown) 130.dp else 40.dp).shadow(12.dp, RoundedCornerShape(50))
            .background(Color.White, RoundedCornerShape(50))
            .padding(horizontal = 20.dp, vertical = 10.dp).testTag("skip").semantics { liveRegion = LiveRegionMode.Polite },
        Color.Black, fontSize = 16.sp, fontWeight = FontWeight.Medium,
    )
}

/** Offers the next episode, and starts it when the count runs out. The count waits while the film is paused. */
@Composable
fun UpNext(next: NextEpisode, counting: Boolean, modifier: Modifier, onPlay: () -> Unit, onKeep: () -> Unit) {
    var left by remember { mutableIntStateOf(10) }
    val play by rememberUpdatedState(onPlay)
    LaunchedEffect(counting) {
        while (counting && left > 0) {
            delay(1_000)
            left--
        }
        if (left == 0) play()
    }
    val focus = remember { FocusRequester() }
    LaunchedEffect(Unit) { focus.requestFocus() }
    Column(
        modifier.padding(40.dp).background(Color.Black.copy(alpha = 0.85f), RoundedCornerShape(12.dp)).padding(20.dp).width(330.dp),
        Arrangement.spacedBy(6.dp),
    ) {
        val which = stringResource(R.string.episode, next.episode.season, next.episode.number)
        Text(stringResource(R.string.up_next) + " · " + which, fontSize = 14.sp, color = QUIET)
        Text(next.episode.name, fontSize = 19.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
        Text(pluralStringResource(R.plurals.starts_in, left, left), fontSize = 14.sp, color = QUIET)
        Row(Modifier.padding(top = 8.dp), Arrangement.spacedBy(12.dp)) {
            Pill(stringResource(R.string.play_now), Modifier.testTag("play-now").focusRequester(focus), onPlay)
            Pill(stringResource(R.string.keep_watching), Modifier.testTag("keep-watching"), onKeep)
        }
    }
}

/** Subtitles change at once. Another sound takes a moment, as Churn prepares it. */
@Composable
fun TracksPanel(request: PlayRequest, subtitles: Int?, onSubtitles: (Track?) -> Unit, onSound: (Track) -> Unit) {
    val focus = remember { FocusRequester() }
    val off = stringResource(R.string.off)
    val texts = if (request.subtitles.isEmpty()) emptyList() else listOf<Track?>(null) + request.subtitles
    val sounds = request.sounds.takeIf { it.size > 1 }.orEmpty()
    // A film can have dozens, so begin at the one chosen, below its heading.
    val chosen = if (texts.isEmpty()) sounds.indexOfFirst { it.index == request.sound } else texts.indexOfFirst { it?.index == subtitles }
    val list = rememberLazyListState(chosen.coerceAtLeast(0))
    LaunchedEffect(Unit) { focus.requestFocus() }
    LazyColumn(
        Modifier.width(340.dp).fillMaxHeight().background(Color.Black.copy(alpha = 0.9f)), list,
        contentPadding = PaddingValues(horizontal = 20.dp, vertical = 32.dp),
    ) {
        section(R.string.subtitles, texts, "subtitles", { it?.index }, { it?.label ?: off }, subtitles, focus, onSubtitles)
        section(R.string.audio, sounds, "sound", { it.index }, { it.label }, request.sound, focus.takeIf { texts.isEmpty() }) {
            if (it.index != request.sound) onSound(it)
        }
    }
}

/** The one chosen has the focus to begin with, when there is a [focus] to give it. */
private fun <T> LazyListScope.section(
    title: Int, tracks: List<T>, name: String, index: (T) -> Int?, label: (T) -> String, chosen: Int?, focus: FocusRequester?, onChoose: (T) -> Unit,
) {
    if (tracks.isEmpty()) return
    item(name) { Text(stringResource(title), Modifier.padding(top = 8.dp, bottom = 6.dp), fontSize = 17.sp, fontWeight = FontWeight.SemiBold) }
    items(tracks, key = { "$name/${index(it)}" }) { track ->
        val here = index(track) == chosen
        val start = if (here && focus != null) Modifier.focusRequester(focus) else Modifier
        Pressable(
            { onChoose(track) }, Modifier.testTag("$name/${index(track) ?: "off"}").then(start).fillMaxWidth().semantics { selected = here },
            RoundedCornerShape(6.dp), scale = 1f, { if (it) Color.White else Color.Transparent },
        ) { focused ->
            Row(Modifier.padding(horizontal = 10.dp, vertical = 7.dp)) {
                val ink = if (focused) Color.Black else Color.White
                Text(if (here) "✓" else "", Modifier.width(22.dp), ink, fontSize = 15.sp)
                Text(label(track), color = ink, fontSize = 15.sp, maxLines = 2, overflow = TextOverflow.Ellipsis)
            }
        }
    }
}
