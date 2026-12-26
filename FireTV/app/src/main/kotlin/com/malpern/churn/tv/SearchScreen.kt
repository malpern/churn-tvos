package com.malpern.churn.tv

import androidx.compose.foundation.focusGroup
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.itemsIndexed
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.focusRestorer
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.tv.material3.Text
import kotlinx.coroutines.delay

private const val LETTERS = "abcdefghijklmnopqrstuvwxyz0123456789"
private const val ACROSS = 6
private val KEY = 44.dp

/** As much as Churn accepts. */
private const val LONGEST = 120

/**
 * Letters on the left and what they find on the right, as they are typed. The keys are the app's own:
 * the TV's keyboard would cover what is found. A real keyboard, or the one in a phone's remote app, types here too.
 */
@Composable
fun SearchScreen(home: Home, model: AppModel) {
    val titles = remember(home.library) { LibraryTitles(home.library) }
    val text = model.searchText.trim()
    var answer by remember { mutableStateOf<SearchAnswer?>(null) }
    LaunchedEffect(text) {
        if (text.isEmpty() || answer?.query == text) return@LaunchedEffect
        delay(400)
        answer = model.search(text)
    }
    val found = remember(text, titles, answer) { SearchMatches(text, titles, answer?.takeIf { it.query == text }) }
    val focus = rememberPageFocus(model, Page.Search.key, "key/a")

    // A name chosen rather than typed goes on to what it finds.
    var chosen by remember { mutableStateOf<String?>(null) }
    val firstFound = remember { FocusRequester() }
    val letters = remember { FocusRequester() }
    fun type(letter: Char) {
        if (model.searchText.length < LONGEST && (letter != ' ' || text.isNotEmpty())) model.searchText += letter
    }
    fun choose(name: String) {
        model.searchText = name.take(LONGEST)
        chosen = name
        runCatching { letters.requestFocus() }
    }
    LaunchedEffect(chosen, found) {
        if (chosen == null || chosen != text || found.isEmpty) return@LaunchedEffect
        delay(100)
        runCatching { firstFound.requestFocus() }
        chosen = null
    }

    Row(
        Modifier.fillMaxSize().padding(start = EDGE).onPreviewKeyEvent { event ->
            val letter = event.nativeKeyEvent.unicodeChar.toChar()
            when {
                event.type != KeyEventType.KeyDown -> false
                event.key == Key.Backspace -> true.also { model.searchText = model.searchText.dropLast(1) }
                letter.isLetterOrDigit() || letter == ' ' -> true.also { type(letter) }
                else -> false
            }
        },
        Arrangement.spacedBy(GAP),
    ) {
        Column(Modifier.width(KEY * ACROSS).padding(top = 32.dp), Arrangement.spacedBy(10.dp)) {
            Text(
                model.searchText.ifEmpty { stringResource(R.string.search_for) }, Modifier.testTag("typed"), fontSize = 20.sp, fontWeight = FontWeight.SemiBold,
                color = if (model.searchText.isEmpty()) QUIET else Color.White, maxLines = 1, overflow = TextOverflow.StartEllipsis,
            )
            Column(Modifier.focusRequester(letters).focusRestorer().focusGroup()) {
                LETTERS.chunked(ACROSS).forEach { row ->
                    Row { row.forEach { letter -> LetterKey("$letter", Modifier.card(focus, "key/$letter"), 1) { type(letter) } } }
                }
                Row {
                    LetterKey(stringResource(R.string.space), Modifier.card(focus, "key/space"), 2) { type(' ') }
                    LetterKey(stringResource(R.string.delete), Modifier.card(focus, "key/delete"), 2) { model.searchText = model.searchText.dropLast(1) }
                    LetterKey(stringResource(R.string.clear), Modifier.card(focus, "key/clear"), 2) { model.searchText = "" }
                }
            }
            val offers = if (text.isEmpty()) model.kept.searches else found.suggestions
            Column {
                offers.filterNot { it == text }.take(4).forEach { name -> Offer(name, Modifier.card(focus, "offer/$name")) { choose(name) } }
            }
        }
        Results(text, found, answered = answer?.query == text, model, firstFound, { Modifier.card(focus, it) }, ::choose)
    }
}

@Composable
private fun LetterKey(label: String, modifier: Modifier, across: Int, onPress: () -> Unit) {
    Pressable(onPress, modifier.size(KEY * across, 38.dp), RoundedCornerShape(6.dp), scale = 1f, { if (it) Color.White else Color.Transparent }) { focused ->
        Text(label, Modifier.align(Alignment.Center), if (focused) Color.Black else Color.White, fontSize = if (label.length == 1) 18.sp else 14.sp)
    }
}

@Composable
private fun Offer(name: String, modifier: Modifier, onChoose: () -> Unit) {
    Pressable(onChoose, modifier.fillMaxWidth(), RoundedCornerShape(6.dp), scale = 1f, { if (it) Color.White else Color.Transparent }) { focused ->
        Text(name, Modifier.padding(horizontal = 10.dp, vertical = 5.dp), if (focused) Color.Black else QUIET, fontSize = 14.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

@Composable
private fun Results(
    text: String, found: SearchMatches, answered: Boolean, model: AppModel, first: FocusRequester, card: (String) -> Modifier, onMeant: (String) -> Unit,
) {
    val sections = listOfNotNull(
        found.person?.let { stringResource(R.string.by_person, it.name) to it.films },
        stringResource(R.string.in_library) to found.inLibrary,
        stringResource(R.string.closest) to found.closest,
    ).filter { it.second.isNotEmpty() }
    val seen = mutableSetOf<String>()
    LazyVerticalGrid(
        GridCells.Fixed(4), Modifier.fillMaxSize().focusRestorer(),
        contentPadding = PaddingValues(start = 10.dp, end = EDGE, top = 32.dp, bottom = 40.dp),
        horizontalArrangement = Arrangement.spacedBy(16.dp), verticalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        found.didYouMean?.let { name ->
            item(span = { GridItemSpan(maxLineSpan) }) {
                Row { Pill(stringResource(R.string.did_you_mean, name), card("meant")) { onMeant(name) } }
            }
        }
        sections.forEachIndexed { section, (title, films) ->
            item(span = { GridItemSpan(maxLineSpan) }) { Text(title, fontSize = 17.sp, fontWeight = FontWeight.SemiBold) }
            // Someone's film can fit what was typed as well.
            itemsIndexed(films.filter { seen.add(it.id) }) { index, film ->
                PosterCard(film, card("found/${film.id}").then(if (section == 0 && index == 0) Modifier.focusRequester(first) else Modifier)) {
                    model.go(Page.Title(film))
                }
            }
        }
        if (answered && text.isNotEmpty() && found.isEmpty) item(span = { GridItemSpan(maxLineSpan) }) {
            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(stringResource(R.string.not_in_library, text), fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
                Text(stringResource(R.string.ask_on_phone), fontSize = 14.sp, color = QUIET)
            }
        }
    }
}
