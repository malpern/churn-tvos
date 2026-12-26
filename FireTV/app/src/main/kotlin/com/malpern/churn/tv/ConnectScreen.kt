package com.malpern.churn.tv

import android.graphics.Bitmap
import android.graphics.Color.BLACK
import android.graphics.Color.WHITE
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.tv.material3.Text
import com.google.zxing.BarcodeFormat
import com.google.zxing.EncodeHintType
import com.google.zxing.qrcode.QRCodeWriter

private val QUIET = Color.White.copy(alpha = 0.7f)

/** Everything before there is a library to show. */
@Composable
fun ConnectScreen(stage: Stage, connecting: Connecting) {
    when (stage) {
        Stage.Looking -> Message(stringResource(R.string.looking), null, Choice(stringResource(R.string.enter_address)) { connecting.askForAddress() })
        is Stage.Address -> AddressScreen(stage, connecting)
        is Stage.Pairing -> PairingScreen(stage, connecting)
        is Stage.Stopped -> Message(
            stringResource(stage.what), stage.said ?: stage.detail?.let { stringResource(it) },
            Choice(stringResource(R.string.sign_in)) { connecting.signIn(stage.server) },
            Choice(stringResource(R.string.other_address)) { connecting.askForAddress() },
        )
        is Stage.Ready -> Unit
    }
}

@Composable
private fun AddressScreen(stage: Stage.Address, connecting: Connecting) {
    var typed by rememberSaveable { mutableStateOf("") }
    val focus = remember { FocusRequester() }
    LaunchedEffect(Unit) { focus.requestFocus() }
    val go = { if (typed.isNotBlank()) connecting.use(typed) }
    BackHandler { connecting.look() }
    // High on the screen, as the TV's keyboard covers the lower half.
    Column(Modifier.fillMaxSize().padding(start = 60.dp, top = 50.dp), Arrangement.spacedBy(12.dp)) {
        Text(stringResource(R.string.address_title), fontSize = 28.sp, fontWeight = FontWeight.Bold)
        Text(stringResource(stage.problem ?: R.string.address_detail), fontSize = 16.sp, color = if (stage.problem != null) Palette.peach else QUIET)
        BasicTextField(
            typed, { typed = it },
            Modifier.width(520.dp).testTag("address").focusRequester(focus),
            textStyle = TextStyle(Color.White, 20.sp), singleLine = true, cursorBrush = SolidColor(Palette.peach),
            keyboardOptions = KeyboardOptions(autoCorrectEnabled = false, keyboardType = KeyboardType.Uri, imeAction = ImeAction.Go),
            keyboardActions = KeyboardActions(onGo = { go() }),
        ) { field ->
            val shape = RoundedCornerShape(8.dp)
            Box(Modifier.background(Color.White.copy(alpha = 0.12f), shape).border(2.dp, Color.White.copy(alpha = 0.5f), shape).padding(14.dp)) { field() }
        }
        Row(horizontalArrangement = Arrangement.spacedBy(16.dp)) {
            Pill(stringResource(if (stage.checking) R.string.looking else R.string.connect), Modifier.testTag("connect"), go)
            Pill(stringResource(R.string.look_again), Modifier.testTag("look")) { connecting.look() }
        }
    }
}

@Composable
private fun PairingScreen(stage: Stage.Pairing, connecting: Connecting) {
    val focus = remember { FocusRequester() }
    LaunchedEffect(Unit) { focus.requestFocus() }
    Row(Modifier.fillMaxSize().padding(horizontal = 60.dp), Arrangement.SpaceBetween, Alignment.CenterVertically) {
        Column(Modifier.width(500.dp), Arrangement.spacedBy(12.dp)) {
            Text(stringResource(R.string.pair_title), fontSize = 28.sp, fontWeight = FontWeight.Bold)
            Text(stringResource(R.string.pair_detail), fontSize = 16.sp, color = QUIET)
            // Read out letter by letter, as it has to be compared.
            val spelled = stage.code.toList().joinToString(" ")
            Text(stage.code, Modifier.testTag("code").semantics { contentDescription = spelled },
                fontSize = 56.sp, fontWeight = FontWeight.Bold, fontFamily = FontFamily.Monospace, letterSpacing = 6.sp)
            Text(stage.server, fontSize = 14.sp, color = QUIET)
            Text(stringResource(R.string.pair_waiting), fontSize = 14.sp, color = QUIET)
            Pill(stringResource(R.string.other_address), Modifier.padding(top = 12.dp).testTag("other").focusRequester(focus)) { connecting.askForAddress() }
        }
        QrCode(stage.approve, 230.dp)
    }
}

/** Black on white with a margin, as phones need. */
@Composable
private fun QrCode(text: String, size: Dp) {
    val code = remember(text) {
        val cells = QRCodeWriter().encode(text, BarcodeFormat.QR_CODE, 0, 0, mapOf(EncodeHintType.MARGIN to 0))
        val dots = IntArray(cells.width * cells.height) { if (cells[it % cells.width, it / cells.width]) BLACK else WHITE }
        Bitmap.createBitmap(dots, cells.width, cells.height, Bitmap.Config.ARGB_8888).asImageBitmap()
    }
    val label = stringResource(R.string.qr)
    Canvas(Modifier.background(Color.White, RoundedCornerShape(12.dp)).padding(20.dp).size(size).semantics { contentDescription = label }) {
        // A whole number of pixels to a dot, and no smoothing, keeps them square.
        val side = (this.size.width / code.width).toInt() * code.width
        val inset = ((this.size.width - side) / 2).toInt()
        drawImage(code, dstOffset = IntOffset(inset, inset), dstSize = IntSize(side, side), filterQuality = FilterQuality.None)
    }
}

data class Choice(val label: String, val action: () -> Unit)

/** A few words in the middle of the screen, and what can be done about them. The first choice has the focus. */
@Composable
fun Message(title: String, detail: String?, vararg choices: Choice) {
    val focus = remember { FocusRequester() }
    LaunchedEffect(title) { focus.requestFocus() }
    Column(Modifier.fillMaxSize().background(Palette.night), Arrangement.spacedBy(12.dp, Alignment.CenterVertically), Alignment.CenterHorizontally) {
        Text(title, fontSize = 22.sp, fontWeight = FontWeight.SemiBold)
        detail?.let { Text(it, fontSize = 16.sp, color = QUIET) }
        Row(Modifier.padding(top = 8.dp), Arrangement.spacedBy(16.dp)) {
            choices.forEachIndexed { index, choice ->
                Pill(choice.label, Modifier.testTag("choice$index").then(if (index == 0) Modifier.focusRequester(focus) else Modifier), choice.action)
            }
        }
    }
}
