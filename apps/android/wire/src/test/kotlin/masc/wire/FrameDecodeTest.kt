// The generated types decode what the server writes: every frame in
// apps/fixtures/keeper_chat/agui_frames.json (the server encoder's output),
// plus the open and closed cases the fixture cannot show.

package masc.wire

import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertIs
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlin.test.fail
import kotlinx.serialization.SerializationException
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import masc.wire.generated.ChatBatchBound
import masc.wire.generated.CustomName
import masc.wire.generated.Frame
import masc.wire.generated.InteractiveOutcome
import masc.wire.generated.OperationState
import masc.wire.generated.ReasoningRole
import masc.wire.generated.Role
import masc.wire.generated.RunOutcomeKind
import masc.wire.generated.WireJson

private class FixtureCase(val name: String, val raw: JsonElement) {
    val frame: Frame = WireJson.decodeFromJsonElement(Frame.serializer(), raw)
}

private fun fixture(): List<FixtureCase> {
    val dir = System.getProperty("masc.fixtures") ?: fail("masc.fixtures is not set")
    val text = File(dir, "agui_frames.json").readText()
    return WireJson.parseToJsonElement(text).jsonArray.map { item ->
        val obj = item.jsonObject
        val name = obj["case"]?.jsonPrimitive?.content ?: fail("a fixture case has no name")
        FixtureCase(name, obj["frame"] ?: fail("$name has no frame"))
    }
}

/** The wire name of a decoded kind; null for an unrecognized one. */
private fun kind(frame: Frame): String? = when (frame) {
    is Frame.RunStarted -> "RUN_STARTED"
    is Frame.RunFinished -> "RUN_FINISHED"
    is Frame.RunError -> "RUN_ERROR"
    is Frame.TextMessageStart -> "TEXT_MESSAGE_START"
    is Frame.TextMessageContent -> "TEXT_MESSAGE_CONTENT"
    is Frame.TextMessageEnd -> "TEXT_MESSAGE_END"
    is Frame.ReasoningStart -> "REASONING_START"
    is Frame.ReasoningMessageStart -> "REASONING_MESSAGE_START"
    is Frame.ReasoningMessageContent -> "REASONING_MESSAGE_CONTENT"
    is Frame.ReasoningMessageEnd -> "REASONING_MESSAGE_END"
    is Frame.ReasoningEnd -> "REASONING_END"
    is Frame.ToolCallStart -> "TOOL_CALL_START"
    is Frame.ToolCallArgs -> "TOOL_CALL_ARGS"
    is Frame.ToolCallEnd -> "TOOL_CALL_END"
    is Frame.MessagesSnapshot -> "MESSAGES_SNAPSHOT"
    is Frame.Custom -> "CUSTOM"
    is Frame.Unrecognized -> null
}

private fun List<FixtureCase>.frame(name: String): Frame =
    firstOrNull { it.name == name }?.frame ?: fail("no fixture case $name")

private fun frame(json: String): Frame = WireJson.decodeFromString(Frame.serializer(), json)

class FrameDecodeTest {
    @Test
    fun everyServerFrameWritesItsFlatWireObject() {
        for (item in fixture()) {
            assertEquals(item.raw, WireJson.encodeToJsonElement(Frame.serializer(), item.frame), item.name)
        }
    }

    @Test
    fun everyServerFrameDecodesAsItsOwnKind() {
        val cases = fixture()
        assertTrue(cases.isNotEmpty())
        for (item in cases) {
            val type = (item.raw as? JsonObject)?.get("type")?.jsonPrimitive?.content
            assertNotNull(type, "${item.name}: fixture frame has no type")
            assertEquals(type, kind(item.frame), item.name)
            val custom = item.frame as? Frame.Custom ?: continue
            val name = custom.value.name
            if (name is CustomName.Unrecognized) {
                fail("${item.name}: CUSTOM name ${name.wireName} is not in the generated type")
            }
        }
    }

    @Test
    fun fieldsCarryTheirWireValues() {
        val cases = fixture()

        val bare = assertIs<Frame.RunError>(cases.frame("run_error without code")).value
        assertNull(bare.code)
        assertTrue(bare.message.isNotEmpty())

        val whole = assertIs<Frame.RunFinished>(cases.frame("run_finished at a whole-second timestamp")).value
        assertEquals(13_000L, whole.timestamp)
        assertEquals(RunOutcomeKind.RunSucceeded, whole.outcome.kind)
        val cancelled = assertIs<Frame.RunFinished>(cases.frame("run_finished cancelled")).value
        assertEquals(RunOutcomeKind.RunCancelled, cancelled.outcome.kind)

        // The response head carries the acceptance; the /ag-ui/events prime has none.
        val queued = assertIs<Frame.RunStarted>(cases.frame("run_started, queued")).value
        assertEquals("1.0", queued.protocolVersion)
        assertEquals(OperationState.Queued, queued.metadata?.masc?.state)
        assertEquals(2L, queued.metadata?.masc?.queuedCount)
        assertNull(queued.metadata?.masc?.interactive)
        val interactive =
            assertIs<Frame.RunStarted>(cases.frame("run_started, interactive with an interrupt error")).value
        assertEquals(InteractiveOutcome.Applied, interactive.metadata?.masc?.interactive?.outcome)
        assertEquals("interrupt_failed", interactive.metadata?.masc?.interactive?.interruptError?.code)
        val prime =
            assertIs<Frame.RunStarted>(cases.frame("run_started on the default thread (/ag-ui/events prime)")).value
        assertNull(prime.metadata)

        val start = assertIs<Frame.TextMessageStart>(cases.frame("text_message_start")).value
        // Milliseconds since the epoch, past what 32 bits hold.
        assertEquals(1_795_821_563_250L, start.timestamp)
        assertEquals(Role.Assistant, start.role)

        val observed =
            assertIs<Frame.TextMessageContent>(cases.frame("text_message_content, response observed")).value
        assertNotNull(observed.metadata.masc.textResponse)
        // One provider response is one message: its start and content share the id.
        assertEquals(start.messageId, observed.messageId)
        val server =
            assertIs<Frame.TextMessageContent>(cases.frame("text_message_content, server text")).value
        assertTrue(server.messageId != start.messageId)
        // The server's own text names no provider response.
        assertNull(server.metadata.masc.textResponse)

        // One thinking block is one reasoning message, apart from the text of
        // the same response.
        val reasoningStart =
            assertIs<Frame.ReasoningMessageStart>(cases.frame("reasoning_message_start")).value
        assertEquals(ReasoningRole.Reasoning, reasoningStart.role)
        assertTrue(reasoningStart.messageId != start.messageId)
        val thought = assertIs<Frame.ReasoningMessageContent>(cases.frame("reasoning_message_content")).value
        assertEquals(reasoningStart.messageId, thought.messageId)
        assertTrue(thought.delta.isNotEmpty())
        assertEquals(0L, thought.metadata.masc.thinkingBlockIndex)

        // The server names the call; the provider's id rides in metadata.masc.
        val toolStart = assertIs<Frame.ToolCallStart>(cases.frame("tool_call_start")).value
        assertTrue(toolStart.toolCallId.startsWith("keeper-tool-"))
        assertEquals("toolu_01", toolStart.metadata.masc.providerToolCallId)
        val bareStart = assertIs<Frame.ToolCallStart>(cases.frame("tool_call_start without provider ids")).value
        assertNull(bareStart.metadata.masc.providerToolCallId)

        // AG-UI 1.0 arguments only append; a rewrite comes as a masc CUSTOM.
        val args = assertIs<Frame.ToolCallArgs>(cases.frame("tool_call_args delta")).value
        assertTrue(args.delta.isNotEmpty())
        val replaced = assertIs<Frame.Custom>(cases.frame("custom KEEPER_TOOL_CALL_ARGS_REPLACED")).value
        assertEquals(CustomName.KeeperToolCallArgsReplaced, replaced.name)

        val batch = assertIs<Frame.Custom>(cases.frame("projected masc.KEEPER_CHAT_BATCH_BOUND")).value
        assertEquals(CustomName.KeeperChatBatchBound, batch.name)
        val binding = WireJson.decodeFromJsonElement(ChatBatchBound.serializer(), batch.value)
        assertEquals("op-2", binding.operationId)
        assertEquals("op-1", binding.executionId)

        val connected = assertIs<Frame.Custom>(cases.frame("projected masc.KEEPER_CONNECTED")).value
        assertEquals(CustomName.KeeperConnected, connected.name)
        assertEquals(JsonNull, connected.value)
        assertNotNull(connected.metadata.masc.runId)
    }

    @Test
    fun anUnknownKindKeepsItsNameAndFrame() {
        val json = """{"type":"FUTURE_KIND","extra":[null,1E+300,1000000000000000000000000000000000000001,0.123456789012345678901,9007199254740993]}"""
        val raw = WireJson.parseToJsonElement(json)
        val decoded = frame(json)
        assertEquals(Frame.Unrecognized("FUTURE_KIND", raw), decoded)
        assertEquals(raw, WireJson.encodeToJsonElement(Frame.serializer(), decoded))
        assertEquals(raw, WireJson.parseToJsonElement(WireJson.encodeToString(Frame.serializer(), decoded)))
    }

    @Test
    fun anUnknownCustomNameKeepsTheName() {
        val custom = assertIs<Frame.Custom>(
            frame(
                """{"type":"CUSTOM","timestamp":1,"name":"KEEPER_FUTURE","value":{},"metadata":{"masc":{"threadId":"t"}}}""",
            ),
        ).value
        assertEquals(CustomName.Unrecognized("KEEPER_FUTURE"), custom.name)
    }

    @Test
    fun aFieldANewerServerAddsIsIgnored() {
        val finished = assertIs<Frame.RunFinished>(
            frame(
                """{"type":"RUN_FINISHED","threadId":"t","runId":"r","timestamp":2,""" +
                    """"outcome":{"type":"success"},"futureField":[1]}""",
            ),
        ).value
        assertEquals("r", finished.runId)
    }

    @Test
    fun closedTypesRefuseWhatTheyDoNotKnow() {
        assertFailsWith<SerializationException> { WireJson.decodeFromString(Role.serializer(), "\"moderator\"") }
        assertFailsWith<SerializationException> { frame("""{"type":"RUN_STARTED","threadId":"t","timestamp":1}""") }
        assertFailsWith<SerializationException> { frame("""{"threadId":"t","timestamp":1}""") }
        assertFailsWith<SerializationException> { frame("""{"type":7,"threadId":"t","timestamp":1}""") }
        // threadId at the top and no metadata.masc: the shape before AG-UI 1.0.
        assertFailsWith<SerializationException> {
            frame("""{"type":"TEXT_MESSAGE_END","threadId":"t","timestamp":1,"messageId":"m"}""")
        }
        // AG-UI 1.0 requires toolCallId on every TOOL_CALL frame. The same frame
        // with one decodes, so the refusal is about the missing id.
        assertIs<Frame.ToolCallEnd>(
            frame(
                """{"type":"TOOL_CALL_END","timestamp":1,"toolCallId":"c","metadata":{"masc":{"threadId":"t","toolStreamScope":0,"toolCallBlockIndex":0}}}""",
            ),
        )
        assertFailsWith<SerializationException> {
            frame(
                """{"type":"TOOL_CALL_END","timestamp":1,"metadata":{"masc":{"threadId":"t","toolStreamScope":0,"toolCallBlockIndex":0}}}""",
            )
        }
        // AG-UI 1.0 requires messageId on TEXT_MESSAGE_CONTENT.
        assertIs<Frame.TextMessageContent>(
            frame(
                """{"type":"TEXT_MESSAGE_CONTENT","timestamp":1,"messageId":"m","delta":"d","metadata":{"masc":{"threadId":"t"}}}""",
            ),
        )
        assertFailsWith<SerializationException> {
            frame("""{"type":"TEXT_MESSAGE_CONTENT","timestamp":1,"delta":"d","metadata":{"masc":{"threadId":"t"}}}""")
        }
        // A reasoning message has the role reasoning and nothing else.
        assertFailsWith<SerializationException> {
            frame(
                """{"type":"REASONING_MESSAGE_START","timestamp":1,"messageId":"r","role":"assistant","metadata":{"masc":{"threadId":"t","reasoningResponse":{"content_generation":1,"stream_scope":0},"thinkingBlockIndex":0}}}""",
            )
        }
    }

    @Test
    fun anOpenNameWritesBackAsItWasRead() {
        val json = JsonPrimitive("KEEPER_FUTURE")
        val name = WireJson.decodeFromJsonElement(CustomName.serializer(), json)
        assertEquals(json, WireJson.encodeToJsonElement(CustomName.serializer(), name))
    }
}
