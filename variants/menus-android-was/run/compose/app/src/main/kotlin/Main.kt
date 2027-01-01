// Shows the page that it is started with, as an app would, and tells where the keyboard begins.
package design.check.app

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.ime
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import java.net.HttpURLConnection
import java.net.URL
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

private suspend fun post(path: String, told: String) = withContext(Dispatchers.IO) {
    runCatching {
        val line = URL("http://127.0.0.1:9099/$path").openConnection() as HttpURLConnection
        line.doOutput = true
        line.outputStream.use { it.write(told.toByteArray()) }
        line.inputStream.use { it.readBytes() }
    }
}

class Main : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        val page = pages.getValue(intent.getStringExtra("page")!!)
        setContent {
            page()
            val high = WindowInsets.ime.getBottom(LocalDensity.current)
            val view = LocalView.current
            LaunchedEffect(Unit) { post("ready", "{}") }
            LaunchedEffect(high) { if (high > 0) post("keyboard", """{"top":${view.rootView.height - high},"scale":1}""") }
        }
    }
}
