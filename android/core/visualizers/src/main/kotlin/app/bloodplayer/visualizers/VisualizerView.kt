package app.bloodplayer.visualizers

import android.opengl.GLSurfaceView
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalLifecycleOwner
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver

/**
 * Обёртка GLSurfaceView (OpenGL ES 3.0) для Jetpack Compose с паузой/возобновлением по жизненному циклу.
 */
@Composable
fun VisualizerView(
    mode: VisualizerMode,
    isPlaying: Boolean,
    accentMix: Float = 0f,
    modifier: Modifier = Modifier,
) {
    val renderer = remember { BloodGlRenderer() }
    renderer.mode = mode
    renderer.isPlaying = isPlaying
    renderer.accentMix = accentMix

    val lifecycleOwner = LocalLifecycleOwner.current
    val glViewHolder = remember { arrayOfNulls<GLSurfaceView>(1) }

    DisposableEffect(lifecycleOwner) {
        val observer = LifecycleEventObserver { _, event ->
            when (event) {
                Lifecycle.Event.ON_RESUME -> glViewHolder[0]?.onResume()
                Lifecycle.Event.ON_PAUSE -> glViewHolder[0]?.onPause()
                else -> Unit
            }
        }
        lifecycleOwner.lifecycle.addObserver(observer)
        onDispose {
            lifecycleOwner.lifecycle.removeObserver(observer)
            glViewHolder[0]?.onPause()
        }
    }

    AndroidView(
        modifier = modifier,
        factory = { ctx ->
            GLSurfaceView(ctx).apply {
                setEGLContextClientVersion(3)
                setRenderer(renderer)
                renderMode = GLSurfaceView.RENDERMODE_CONTINUOUSLY
                glViewHolder[0] = this
            }
        },
        update = {
            renderer.mode = mode
            renderer.isPlaying = isPlaying
            renderer.accentMix = accentMix
        },
    )
}
