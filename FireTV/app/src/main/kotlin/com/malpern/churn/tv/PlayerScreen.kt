package com.malpern.churn.tv

import androidx.activity.compose.BackHandler
import androidx.annotation.OptIn
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.background
import androidx.compose.foundation.focusable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEvent
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.net.toUri
import androidx.lifecycle.compose.LifecycleStartEffect
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.TrackSelectionOverride
import androidx.media3.common.Tracks
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.okhttp.OkHttpDataSource
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.ui.PlayerView
import androidx.tv.material3.Text
import kotlin.time.Duration
import kotlin.time.Duration.Companion.milliseconds
import kotlinx.coroutines.delay

/**
 * How much of a film to hold ready. The player's own 125 MB and more is above what an old stick lets
 * an app have, and filling that ends the app. 96 MB is half a minute of a typical 4K film.
 */
fun filmMemory(appMemory: Long): Int = (appMemory / 3).coerceAtMost(96L shl 20).toInt()

/** What the player is doing, as the screen draws it. */
class Playback(val player: ExoPlayer) : Player.Listener {
    var position by mutableStateOf(Duration.ZERO)
    var length by mutableStateOf(Duration.ZERO)
        private set
    var wantsToPlay by mutableStateOf(true)
        private set
    var ended by mutableStateOf(false)
        private set
    var failed by mutableStateOf(false)
        private set

    /** It has played, at the place it was to start from. */
    var started by mutableStateOf(false)
        private set
    var skipped by mutableStateOf(0)

    /** Churn knows it started. */
    var told = false

    /** The whole film, once known. Until then nothing can be skipped. */
    val skipping get() = length.takeIf { it > Duration.ZERO }?.let { skips?.takeIf { s -> s.first == it }?.second ?: Skipping(it).also { s -> skips = it to s } }
    private var skips: Pair<Duration, Skipping>? = null

    override fun onEvents(player: Player, events: Player.Events) {
        wantsToPlay = player.playWhenReady
        ended = player.playbackState == Player.STATE_ENDED
        if (player.playbackState == Player.STATE_READY) {
            failed = false
            started = true
        }
        player.duration.takeIf { it != C.TIME_UNSET }?.let { length = it.milliseconds }
        update()
    }

    override fun onPlayerError(error: PlaybackException) {
        // Decoders and sound outputs have codes from 4000; files that can't be read, from 3000.
        if (error.errorCode in 3000..5999) unplayable = true
        failed = true
    }

    fun update() {
        position = player.currentPosition.milliseconds
    }

    /** This TV has no way to show the picture, or play the sound, as it is. */
    var unplayable by mutableStateOf(false)
        private set

    override fun onTracksChanged(tracks: Tracks) {
        val missing = { type: Int -> tracks.containsType(type) && !tracks.isTypeSupported(type, true) }
        if (missing(C.TRACK_TYPE_VIDEO) || missing(C.TRACK_TYPE_AUDIO)) unplayable = true
        choose(tracks)
    }

    /** Which of Churn's subtitles are showing. */
    var subtitles by mutableStateOf<Int?>(null)
        private set

    fun show(track: Int?) {
        subtitles = track
        choose(player.currentTracks)
    }

    /** Only the subtitles Churn lists are ever shown, not those an MKV carries as well, which are the same ones. */
    @OptIn(UnstableApi::class)
    private fun choose(tracks: Tracks) {
        val group = tracks.groups.firstOrNull {
            it.type == C.TRACK_TYPE_TEXT && subtitles != null && it.mediaTrackGroup.getFormat(0).id?.endsWith(subtitleId(subtitles)) == true
        }?.mediaTrackGroup
        player.trackSelectionParameters = player.trackSelectionParameters.buildUpon().clearOverridesOfType(C.TRACK_TYPE_TEXT)
            .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, group == null).apply { group?.let { addOverride(TrackSelectionOverride(it, 0)) } }.build()
    }

    fun retry() {
        failed = false
        player.prepare()
        player.play()
    }
}

private val MEDIA_KEYS = setOf(
    Key.MediaPlayPause, Key.MediaPlay, Key.MediaPause, Key.MediaFastForward, Key.MediaRewind, Key.MediaSkipForward, Key.MediaSkipBackward,
)

private fun subtitleId(track: Int?) = "churn-$track"

/** A film, filling the screen. Pressing anything shows where it is; the bar goes by itself while it plays. */
@OptIn(UnstableApi::class)
@Composable
fun PlayerScreen(request: PlayRequest, model: AppModel) {
    val context = LocalContext.current
    val playback = remember(request) {
        val movie = AudioAttributes.Builder().setUsage(C.USAGE_MEDIA).setContentType(C.AUDIO_CONTENT_TYPE_MOVIE).build()
        val sources = DefaultMediaSourceFactory(context).setDataSourceFactory(DefaultDataSource.Factory(context, OkHttpDataSource.Factory(model.films)))
        val ahead = DefaultLoadControl.Builder().setTargetBufferBytes(filmMemory(Runtime.getRuntime().maxMemory())).build()
        val player = ExoPlayer.Builder(context).setMediaSourceFactory(sources).setLoadControl(ahead).setAudioAttributes(movie, true).setHandleAudioBecomingNoisy(true).build()
        Playback(player).also {
            player.addListener(it)
            val film = MediaItem.Builder().setUri(request.stream).apply { if (request.isHls) setMimeType(MimeTypes.APPLICATION_M3U8) }
                .setSubtitleConfigurations(request.subtitles.map { track ->
                    MediaItem.SubtitleConfiguration.Builder(track.url.orEmpty().toUri()).setId(subtitleId(track.index)).setMimeType(MimeTypes.TEXT_VTT)
                        .setLanguage(track.language).build()
                }).build()
            it.show(request.subtitlesToStart(model.kept.subtitles))
            player.setMediaItem(film, request.start.inWholeMilliseconds)
            player.playWhenReady = true
            player.prepare()
        }
    }
    DisposableEffect(playback) { onDispose { playback.player.release() } }

    // Leaving for the stick's own Home pauses it, and coming back finds it paused there.
    LifecycleStartEffect(playback) { onStopOrDispose { playback.player.pause() } }

    // Something else is on its way, and Churn has been told where this stopped.
    var leaving by remember { mutableStateOf(false) }

    // Churn hears that it started, then where it is on every pause, resume and skip and each 10 seconds.
    fun tell(kind: Report.Kind) = model.report(request, Report(kind, playback.player.currentPosition.milliseconds, !playback.wantsToPlay))
    LaunchedEffect(playback.started, playback.wantsToPlay, playback.skipped, playback.unplayable, leaving) {
        if (!playback.started || playback.unplayable || leaving) return@LaunchedEffect
        if (!playback.told) tell(Report.Kind.START) else tell(Report.Kind.PROGRESS)
        playback.told = true
        while (playback.wantsToPlay) {
            delay(10_000)
            tell(Report.Kind.PROGRESS)
        }
    }

    // Converted, it plays on anything; if even that fails, the screen says so.
    LaunchedEffect(playback.unplayable) {
        if (playback.unplayable && request.quality == Quality.MAX) model.simplify(request, playback.position.coerceAtLeast(request.start))
    }

    // Counts presses, so each one keeps the bar up a little longer.
    var presses by remember { mutableStateOf(0) }
    var barAsked by remember { mutableStateOf(false) }
    var target by remember { mutableStateOf<Duration?>(null) }
    // Leaving straight after a skip keeps the place skipped to.
    val stop by rememberUpdatedState {
        val at = target ?: playback.player.currentPosition.milliseconds
        // One that never got going stays where it was, unless the person moved it.
        val moved = target != null || playback.skipped > 0
        model.stopped(if (playback.started || moved) at else request.start, finished = playback.ended)
    }

    // The next episode is offered as the credits start, and starts by itself unless told to keep watching.
    val offerAt = remember(request) { offerNextAt(request.runtime, request.segments, request.next) }
    var declined by remember { mutableStateOf(false) }
    val offered by remember { derivedStateOf { offerAt != null && !declined && !leaving && playback.started && playback.position >= offerAt } }
    fun goOn() {
        if (leaving) return
        leaving = true
        model.goOn(request)
    }
    LaunchedEffect(playback.ended) {
        if (playback.ended) if (offerAt != null && !declined) goOn() else stop()
    }

    // Skip Intro shows for a while as the intro starts, not all through it: then OK pauses again.
    val part by remember { derivedStateOf { SkipAction.at(playback.position, request.segments)?.takeUnless { it.kind == SkipAction.Kind.CREDITS && offerAt != null && !declined } } }
    var skipShown by remember { mutableStateOf(false) }
    LaunchedEffect(part) {
        skipShown = part != null
        delay(10_000)
        skipShown = false
    }
    val skip = part?.takeIf { skipShown && playback.wantsToPlay && playback.started && !offered }

    var choosing by remember { mutableStateOf(false) }
    val hasTracks = request.subtitles.isNotEmpty() || request.sounds.size > 1
    val barShown = !offered && !choosing && (barAsked || !playback.wantsToPlay || target != null)
    LaunchedEffect(presses) {
        delay(4_000)
        barAsked = false
    }
    LaunchedEffect(target) {
        if (target == null) return@LaunchedEffect
        delay(500)
        playback.skipping?.finish()?.let { playback.player.seekTo(it.inWholeMilliseconds) }
        playback.skipped++
        playback.update()
        target = null
    }
    LaunchedEffect(playback) {
        while (true) {
            playback.update()
            delay(500)
        }
    }

    BackHandler {
        when {
            choosing -> choosing = false
            offered -> declined = true
            barAsked && playback.wantsToPlay -> barAsked = false
            else -> stop()
        }
    }

    val focus = remember { FocusRequester() }
    val covered = playback.failed || offered || choosing
    LaunchedEffect(covered) { if (!covered) focus.requestFocus() }
    fun press(event: KeyEvent): Boolean {
        val player = playback.player
        val forward = when (event.key) {
            Key.DirectionRight, Key.MediaFastForward, Key.MediaSkipForward -> true
            Key.DirectionLeft, Key.MediaRewind, Key.MediaSkipBackward -> false
            else -> null
        }
        when {
            // The buttons over the film have the arrows and OK; the film's own keys still work.
            covered && event.key !in MEDIA_KEYS -> return false
            skip != null && event.key in setOf(Key.DirectionCenter, Key.Enter) -> {
                if (event.type == KeyEventType.KeyDown && event.nativeKeyEvent.repeatCount == 0) {
                    player.seekTo(skip.to.inWholeMilliseconds)
                    playback.skipped++
                    playback.update()
                }
                return true
            }
            hasTracks && (event.key == Key.DirectionDown || event.key == Key.Menu) -> {
                if (event.type == KeyEventType.KeyDown) choosing = true
                return true
            }
            forward != null -> if (event.type == KeyEventType.KeyDown) {
                playback.update()
                target = playback.skipping?.press(forward, playback.position, event.nativeKeyEvent.repeatCount)
            }
            event.key in setOf(Key.DirectionCenter, Key.Enter, Key.MediaPlayPause) ->
                if (event.type == KeyEventType.KeyDown && event.nativeKeyEvent.repeatCount == 0) {
                    if (player.playWhenReady) player.pause() else player.play()
                }
            event.key == Key.MediaPlay -> player.play()
            event.key == Key.MediaPause -> player.pause()
            event.key == Key.DirectionUp || event.key == Key.DirectionDown -> Unit
            else -> return false
        }
        barAsked = true
        presses++
        return true
    }

    Box(Modifier.fillMaxSize().background(Color.Black).onKeyEvent(::press)) {
        Film(playback.player, barShown)
        if (playback.unplayable && request.quality == Quality.MAX) {
            // On its way, converted.
        } else if (playback.failed) {
            Problem(request.title) { playback.retry() }
        } else {
            Box(Modifier.fillMaxSize().testTag("player").focusRequester(focus).focusable(!covered))
            skip?.let { SkipButton(stringResource(it.kind.label), Modifier.align(Alignment.BottomEnd), barShown) }
            AnimatedVisibility(barShown, Modifier.align(Alignment.BottomStart), enter = fadeIn(), exit = fadeOut()) {
                Bar(request, playback, target, hasTracks)
            }
            if (offered) request.next?.let { next ->
                UpNext(next, playback.wantsToPlay, Modifier.align(Alignment.BottomEnd), onPlay = ::goOn) { declined = true }
            }
            AnimatedVisibility(choosing, Modifier.align(Alignment.CenterEnd), enter = fadeIn(), exit = fadeOut()) {
                TracksPanel(request, playback.subtitles, onSubtitles = { track ->
                    playback.show(track?.index)
                    model.kept.subtitles = if (track == null) Kept.OFF else track.language
                }, onSound = { track ->
                    leaving = true
                    playback.player.pause()
                    model.hear(request, track.index, playback.position)
                })
            }
        }
    }
}

/** The picture, on a surface of its own: the only way an old stick shows 4K and HDR. Subtitles are drawn over it. */
@OptIn(UnstableApi::class)
@Composable
private fun Film(player: Player, barShown: Boolean) {
    val lift = with(LocalDensity.current) { 90.dp.toPx() }
    AndroidView(
        { context ->
            PlayerView(context).apply {
                useController = false
                isFocusable = false
                keepScreenOn = true
                setShowBuffering(PlayerView.SHOW_BUFFERING_WHEN_PLAYING)
                this.player = player
            }
        },
        Modifier.fillMaxSize(),
        onRelease = { it.player = null },
        // Subtitles move up out of the bar's way.
        update = { it.subtitleView?.translationY = if (barShown) -lift else 0f },
    )
}

@Composable
private fun Bar(request: PlayRequest, playback: Playback, target: Duration?, hasTracks: Boolean) {
    val at = target ?: playback.position
    val part = if (playback.length > Duration.ZERO) (at / playback.length).toFloat().coerceIn(0f, 1f) else 0f
    Column(
        Modifier.fillMaxWidth().background(Brush.verticalGradient(listOf(Color.Transparent, Color.Black.copy(alpha = 0.85f))))
            .padding(start = 40.dp, end = 40.dp, top = 60.dp, bottom = 32.dp),
        Arrangement.spacedBy(8.dp),
    ) {
        val episode = request.episode?.let { stringResource(R.string.episode, it.season, it.number) }
        listOfNotNull(request.subtitle, episode).takeIf { it.isNotEmpty() }?.let { Text(it.joinToString(" · "), fontSize = 14.sp, color = QUIET) }
        Row(Modifier.fillMaxWidth(), Arrangement.SpaceBetween, Alignment.Bottom) {
            Text(request.title, fontSize = 22.sp, fontWeight = FontWeight.SemiBold)
            if (hasTracks) Text("▼  " + stringResource(R.string.tracks), fontSize = 14.sp, color = QUIET)
        }
        Box(Modifier.fillMaxWidth().height(6.dp).clip(RoundedCornerShape(50)).background(Color.White.copy(alpha = 0.3f))) {
            Box(Modifier.fillMaxWidth(part).height(6.dp).background(Color.White))
        }
        Row(Modifier.fillMaxWidth(), Arrangement.SpaceBetween) {
            Text((if (playback.wantsToPlay) "" else "❚❚  ") + clock(at), Modifier.testTag("position"), fontSize = 14.sp)
            Text("-" + clock(playback.length - at), fontSize = 14.sp, color = QUIET)
        }
    }
}

@Composable
private fun Problem(title: String, onRetry: () -> Unit) {
    val focus = remember { FocusRequester() }
    LaunchedEffect(Unit) { focus.requestFocus() }
    Column(Modifier.fillMaxSize().background(Palette.night), Arrangement.spacedBy(12.dp, Alignment.CenterVertically), Alignment.CenterHorizontally) {
        Text(stringResource(R.string.cannot_play, title), fontSize = 22.sp, fontWeight = FontWeight.SemiBold)
        Text(stringResource(R.string.cannot_play_detail), fontSize = 16.sp, color = QUIET)
        Pill(stringResource(R.string.try_again), Modifier.testTag("retry").focusRequester(focus), onRetry)
    }
}
