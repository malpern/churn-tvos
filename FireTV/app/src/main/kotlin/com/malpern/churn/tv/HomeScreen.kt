package com.malpern.churn.tv

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.focusRestorer
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.tv.material3.Text
import kotlinx.coroutines.launch

/** Watching first: what's in progress, at the top, with Resume focused. */
@Composable
fun HomeScreen(home: Home, model: AppModel, onSignOut: () -> Unit) {
    // The picture behind the page: the hero's, or that of the card in focus.
    var shelfArt by remember { mutableStateOf<String?>(null) }
    val first = home.library.firstOrNull { it.isMovie } ?: home.library.firstOrNull()
    val focus = rememberPageFocus(model, HOME, if (home.hero != null) HERO else first?.let { (if (it.isMovie) "movies/" else "shows/") + it.id })
    fun card(key: String, art: String?) = Modifier.card(focus, key) { shelfArt = art }

    PageBackdrop(shelfArt ?: home.hero?.backdrop, dimmed = shelfArt != null)
    val page = rememberLazyListState()
    val scope = rememberCoroutineScope()
    // Back at the top, show all of it and not only the button.
    val whole = Modifier.onFocusChanged { if (it.isFocused) scope.launch { page.animateScrollToItem(0) } }
    // Room for a row's title above a card, and its own below.
    KeepInView(before = 64.dp, after = 72.dp) { LazyColumn(
        Modifier.fillMaxSize(), page,
        contentPadding = PaddingValues(bottom = 40.dp),
        verticalArrangement = Arrangement.spacedBy(28.dp),
    ) {
        home.hero?.let { hero ->
            item(HERO) {
                Box {
                    Hero(hero, card(HERO, null).then(whole)) { model.play(hero.id, hero.title) }
                    SearchPill(card("search", null).then(whole), model)
                }
            }
        } ?: item("top") { SearchPill(card("search", null).then(whole), model) }
        shelf("continue", home.inProgress, { it.id }, { stringResource(R.string.continue_watching) }) { item, key ->
            StillCard(item, card(key, item.backdrop)) { model.play(item.id, item.title) }
        }
        shelf("next", home.upNext, { it.id }, { stringResource(R.string.up_next) }) { item, key ->
            StillCard(item, card(key, item.backdrop)) { model.play(item.id, item.title) }
        }
        shelf("movies", home.movies, { it.id }, { stringResource(R.string.movies) }) { item, key ->
            PosterCard(item, card(key, item.backdrop)) { model.go(Page.Title(item)) }
        }
        shelf("shows", home.shows, { it.id }, { stringResource(R.string.shows) }) { item, key ->
            PosterCard(item, card(key, item.backdrop)) { model.go(Page.Title(item)) }
        }
        model.signedIn?.let { signedIn ->
            item("account") {
                Row(Modifier.padding(horizontal = EDGE), Arrangement.spacedBy(16.dp), Alignment.CenterVertically) {
                    Pill(stringResource(R.string.sign_out), card("account", null), onSignOut)
                    val (server, person) = signedIn
                    Text(if (person.isEmpty()) stringResource(R.string.signed_in, server) else stringResource(R.string.signed_in_as, server, person),
                        fontSize = 13.sp, color = Color.White.copy(alpha = 0.7f))
                }
            }
        }
    } }
}

const val HERO = "hero"
const val HOME = "home"

@Composable
private fun SearchPill(modifier: Modifier, model: AppModel) =
    Pill(stringResource(R.string.search), Modifier.padding(start = EDGE, top = 28.dp).then(modifier)) { model.go(Page.Search) }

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

/** A wide still with a progress bar; plays straight away. */
@Composable
private fun StillCard(item: WatchingItem, modifier: Modifier, onPlay: () -> Unit) {
    val watched = stringResource(R.string.watched, (item.progress * 100).toInt())
    Column(Modifier.width(200.dp)) {
        Art(item.still, listOfNotNull(item.title, item.episode?.name).joinToString(", "), 200.dp, 112.dp,
            modifier.semantics { if (!item.isUpNext) stateDescription = watched }, onPlay) {
            if (!item.isUpNext) Progress(item.progress)
        }
        CardTitle(item.title)
        item.episode?.let { Text(episodeLine(it), fontSize = 12.sp, color = Color.White.copy(alpha = 0.7f), maxLines = 1) }
    }
}
