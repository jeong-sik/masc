// Touches everything on the screen that one can tick, in the turn of turns.json, and holds what is on then against the page in a browser.
package design.check.app

import android.util.Log
import android.view.accessibility.AccessibilityNodeInfo
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.state.ToggleableState
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.hasScrollAction
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.SemanticsNodeInteraction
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
    /** Brings it where somebody can touch it: on the screen, and not behind the bar that stays below. */
    private fun shown(one: SemanticsNodeInteraction): SemanticsNodeInteraction {
        runCatching {
            one.performScrollTo()
            val high = rule.onRoot().fetchSemanticsNode().size.height
            if (one.fetchSemanticsNode().boundsInRoot.center.y > 0.8f * high) rule.onAllNodes(hasScrollAction())[0].performSemanticsAction(SemanticsActions.ScrollBy) { it(0f, 0.3f * high) }
        }
        rule.waitForIdle()
        return one
    }

    /** What the system tells a screen reader of the fields to write in. */
    private fun heard(): String {
        fun all(one: AccessibilityNodeInfo?): List<AccessibilityNodeInfo> = if (one == null) emptyList() else listOf(one) + (0 until one.childCount).flatMap { all(one.getChild(it)) }
        val eyes = InstrumentationRegistry.getInstrumentation().uiAutomation
        eyes.serviceInfo = eyes.serviceInfo.apply { flags = flags or android.accessibilityservice.AccessibilityServiceInfo.FLAG_RETRIEVE_INTERACTIVE_WINDOWS }
        Thread.sleep(500)
        return eyes.windows.mapNotNull { it.root }.flatMap(::all).filter { it.className == "android.widget.EditText" }.joinToString { "text «${it.text}», hint «${it.hintText}», description «${it.contentDescription}», password ${it.isPassword}" }
    }

    @Test fun whatOneTouches() {
        val told = JSONObject(InstrumentationRegistry.getInstrumentation().context.assets.open("turns.json").use { it.readBytes().decodeToString() })
        val labels = told.getJSONArray("labels").let { all -> List(all.length()) { all.getString(it) } }
        val turns = told.getJSONArray("turns")
        rule.setContent { TouchedScreen() }
        rule.waitForIdle()
        fun tick(label: String) = rule.onNode(hasContentDescription(label))
        fun on() = labels.map { label ->
            val has = tick(label).fetchSemanticsNode().config
            has.getOrNull(SemanticsProperties.Selected) ?: (has.getOrNull(SemanticsProperties.ToggleableState) == ToggleableState.On)
        }
        val wrong = mutableListOf<String>()
        fun held(what: String, page: List<Boolean>) { val now = on(); if (now != page) { wrong += what; log("$what: $now and not $page") } }
        held("begins", told.getJSONArray("on").on())
        for (i in 0 until turns.length()) {
            val turn = turns.getJSONObject(i)
            val label = turn.getString("touch")
            shown(tick(label)).performClick()
            rule.waitForIdle()
            held(label, turn.getJSONArray("on").on())
        }
        log("${turns.length() + 1 - wrong.size} of ${turns.length()} touches and the beginning are as on the page")
        val memo = rule.onAllNodes(hasSetTextAction())[0]
        shown(memo).performTextInput("bread")
        log("typed: ${memo.fetchSemanticsNode().config.getOrNull(SemanticsProperties.EditableText)}")
        val secret = rule.onAllNodes(hasSetTextAction())[1]
        shown(secret).performTextInput("rye-44")
        // The keyboard comes up by itself, and what the screen does about it goes by the clock of the test.
        repeat(30) { Thread.sleep(100); rule.waitForIdle() }
        log("the field is at ${secret.fetchSemanticsNode().boundsInRoot} of ${rule.onRoot().fetchSemanticsNode().size}")
        log("a reader hears: ${generateSequence(::heard).take(8).firstOrNull { it.isNotEmpty() } ?: ""}")
        InstrumentationRegistry.getInstrumentation().uiAutomation.executeShellCommand("screencap -p /data/local/tmp/secret.png").close()
        Thread.sleep(2000)
        fun inside() = rule.onAllNodes(hasText("열어야 보이는 글이에요")).fetchSemanticsNodes().size
        val before = inside()
        shown(rule.onNode(hasText("더 보기"))).performClick()
        rule.waitForIdle()
        log("closed: $before, touched: ${inside()}")
        assertEquals(emptyList<String>(), wrong)
    }
}
