package design.check.app

import android.os.Build
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.layout
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.dp
import design.check.Told
import java.net.HttpURLConnection
import java.net.URL
import kotlin.math.min
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

class Page(val ground: Color, val screen: @Composable () -> Unit, val content: @Composable (Modifier) -> Unit)

class Main : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        setContent { Check() }
    }
}

/** Asks the machine that drives this phone, or tells it something. */
private suspend fun ask(path: String, told: JSONObject? = null): String = withContext(Dispatchers.IO) {
    val line = URL("http://127.0.0.1:9099/$path").openConnection() as HttpURLConnection
    line.readTimeout = 60_000
    if (told != null) { line.doOutput = true; line.outputStream.use { it.write(told.toString().toByteArray()) } }
    line.inputStream.use { it.readBytes().decodeToString() }
}
private suspend fun settled() {
    var before = emptyMap<String, List<Float>>()
    var same = 0
    repeat(40) {
        delay(150)
        val now = Told.boxes.mapValues { it.value.toList() }
        same = if (now == before && now.isNotEmpty()) same + 1 else 0
        before = now
        if (same >= 4) return
    }
}
/** As wide as was asked for, also where the phone is less wide. */
private fun Modifier.wide(width: Int) = layout { measurable, room ->
    val px = width.dp.roundToPx()
    val it = measurable.measure(Constraints(minWidth = px, maxWidth = px))
    layout(min(px, room.maxWidth), it.height) { it.place(0, 0) }
}

private const val STEP = 700

@Composable
private fun Check() {
    var name by remember { mutableStateOf("") }
    var width by remember { mutableIntStateOf(390) }
    var whole by remember { mutableStateOf(false) }
    val scroll = rememberScrollState()
    val density = LocalDensity.current
    LaunchedEffect(Unit) {
        name = ask("page").trim()
        ask("said", JSONObject().put("text", "Android ${Build.VERSION.RELEASE}, density ${density.density}, letters ${density.fontScale}"))
        val all = JSONObject()
        for (one in listOf(360, 440, 390)) {
            width = one
            settled()
            all.put("$one", JSONObject().also { page -> for ((mark, at) in Told.boxes) page.put(mark, JSONArray(at.map { it.toDouble() / density.density } + (Told.unseen[mark] ?: 0))) })
        }
        ask("boxes", all)
        val step = with(density) { STEP.dp.roundToPx() }
        var y = 0
        while (true) {
            scroll.scrollTo(y)
            delay(400)
            ask("shoot", JSONObject().put("y", (y / density.density).toInt()))
            if (y >= scroll.maxValue || y > 9 * step) break
            y = min(y + step, scroll.maxValue)
        }
        val high = scroll.maxValue
        whole = true
        delay(900)
        ask("shoot", JSONObject().put("y", 9999))
        ask("done", JSONObject().put("high", high / density.density))
    }
    val page = pages[name] ?: return
    if (whole) page.screen() else Box(Modifier.fillMaxSize().background(page.ground).verticalScroll(scroll)) { page.content(Modifier.wide(width)) }
}
