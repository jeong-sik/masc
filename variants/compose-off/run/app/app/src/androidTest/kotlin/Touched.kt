// Holds what is off on the screen, and what is on after each touch, against the page in a browser. Then writes in fields that are on and off.
package design.check.app

import android.util.Log
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.state.ToggleableState
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.SemanticsNodeInteraction
import androidx.compose.ui.test.click
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.swipe
import androidx.test.platform.app.InstrumentationRegistry
import design.touched.TouchedScreen
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test

private fun JSONArray.on() = List(length()) { getBoolean(it) }

class Touched {
    @get:Rule val rule = createComposeRule()

    private fun log(line: String) = Log.i("touched", line)
    private fun shown(one: SemanticsNodeInteraction): SemanticsNodeInteraction { runCatching { one.performScrollTo() }; rule.waitForIdle(); return one }
    private fun shoot(name: String) { Thread.sleep(300); InstrumentationRegistry.getInstrumentation().uiAutomation.executeShellCommand("screencap -p /data/local/tmp/$name.png").close(); Thread.sleep(1500) }

    @Test fun whatOneTouches() {
        val told = JSONObject(InstrumentationRegistry.getInstrumentation().context.assets.open("turns.json").use { it.readBytes().decodeToString() })
        val labels = told.getJSONArray("labels").let { all -> List(all.length()) { all.getString(it) } }
        val turns = told.getJSONArray("turns")
        val named = told.getJSONArray("named").let { all -> List(all.length()) { all.getJSONObject(it) } }
        rule.setContent { TouchedScreen() }
        rule.waitForIdle()
        shoot("begins")
        val isField = SemanticsMatcher.keyIsDefined(SemanticsProperties.EditableText)
        val fields = named.filter { it.getString("kind") in listOf("write", "choose") }.map { it.getString("name") }
        // Those to write in come in the order of the page. Whatever can be pressed has its words or its name.
        fun of(name: String, kind: String) = when (kind) {
            "write", "choose" -> rule.onAllNodes(isField)[fields.indexOf(name)]
            "press" -> rule.onNode(hasText(name).or(hasContentDescription(name)))
            else -> rule.onNode(hasContentDescription(name))
        }
        val wrong = mutableListOf<String>()
        for (one in named) {
            val name = one.getString("name")
            val has = of(name, one.getString("kind")).fetchSemanticsNode().config
            val isOff = has.contains(SemanticsProperties.Disabled)
            if (isOff != one.getBoolean("off")) { wrong += name; log("$name (${one.getString("kind")}): ${if (isOff) "OFF" else "ON"}, and not on the page") }
            if (one.getString("kind") == "press" && has.getOrNull(SemanticsProperties.Role) == null) log("$name has no role")
        }
        log("${named.size - wrong.size} of ${named.size} are on or off as on the page")
        fun tick(label: String) = rule.onNode(hasContentDescription(label))
        fun on() = labels.map { label ->
            val has = tick(label).fetchSemanticsNode().config
            has.getOrNull(SemanticsProperties.Selected) ?: (has.getOrNull(SemanticsProperties.ToggleableState) == ToggleableState.On)
        }
        fun held(what: String, page: List<Boolean>) { val now = on(); if (now != page) { wrong += what; log("$what: $now and not $page") } }
        held("begins", told.getJSONArray("on").on())
        val before = wrong.size
        for (i in 0 until turns.length()) {
            val turn = turns.getJSONObject(i)
            val label = turn.getString("touch")
            shown(tick(label)).performTouchInput { click() }
            rule.waitForIdle()
            held(label, turn.getJSONArray("on").on())
        }
        log("${turns.length() - (wrong.size - before)} of ${turns.length()} touches leave on what the page has on")
        fun words(name: String) = of(name, "write").fetchSemanticsNode().config.getOrNull(SemanticsProperties.EditableText)?.text
        for (one in named.filter { it.getString("kind") in listOf("write", "choose") }) {
            val name = one.getString("name")
            val was = words(name)
            shown(of(name, "write")).performTouchInput { click() }
            rule.waitForIdle()
            val isFocused = of(name, "write").fetchSemanticsNode().config.getOrNull(SemanticsProperties.Focused) == true
            val said = runCatching { of(name, "write").performTextInput("!") }
            rule.waitForIdle()
            val isOff = one.getBoolean("off")
            log("$name (${if (isOff) "off" else "on"}): ${if (isFocused) "focused" else "not focused"}, $was → ${words(name)}${said.exceptionOrNull()?.let { ", refused" } ?: ""}")
            if (isFocused == isOff || (words(name) == was) != isOff) wrong += "$name to write in"
        }
        for (one in named.filter { it.getString("kind") == "slide" }) {
            val name = one.getString("name")
            fun at() = of(name, "slide").fetchSemanticsNode().config.getOrNull(SemanticsProperties.ProgressBarRangeInfo)?.current
            val was = at()
            shown(of(name, "slide")).performTouchInput { swipe(center, Offset(0.9f * width, centerY)) }
            rule.waitForIdle()
            log("$name (${if (one.getBoolean("off")) "off" else "on"}): $was → ${at()}")
            if ((at() == was) != one.getBoolean("off")) wrong += "$name to slide"
        }
        shoot("ends")
        assertEquals(emptyList<String>(), wrong)
    }
}
