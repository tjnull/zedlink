package dev.zedlink.app

import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.test.core.app.ActivityScenario
import androidx.test.platform.app.InstrumentationRegistry
import java.util.UUID
import org.junit.Assume.assumeTrue
import org.junit.Rule
import org.junit.Test

/** Opt-in. The selected disposable thread must use test_acp_chat_review.py --scripted-agent. */
@OptIn(ExperimentalTestApi::class)
class AcpReviewRoundTripTest {
    @get:Rule val compose = createEmptyComposeRule()

    private fun awaitNode(matcher: SemanticsMatcher, timeout: Long = 20_000): SemanticsNodeInteraction {
        compose.waitUntil(timeout) { compose.onAllNodes(matcher).fetchSemanticsNodes().isNotEmpty() }
        return compose.onAllNodes(matcher).onFirst()
    }

    @Test fun agentEditSummaryOpensWorkingTree() {
        val args = InstrumentationRegistry.getArguments()
        val thread = args.getString("zedlinkThreadId").orEmpty()
        assumeTrue(args.getString("zedlinkEditReview") == "1" && thread.isNotBlank())

        ActivityScenario.launch(MainActivity::class.java).use {
            awaitNode(hasText("Shared") and hasClickAction()).performClick()
            awaitNode(hasTestTag("thread-$thread")).performClick()
            val summary = hasText("Review edits ·", substring = true) and hasClickAction()
            awaitNode(summary).performClick()
            awaitNode(hasText("GIT CHANGES ·", substring = true)).assertIsDisplayed()
            compose.onNodeWithText("KEEP ALL").assertIsDisplayed()
            compose.onNodeWithText("REJECT ALL").assertIsDisplayed()
            compose.onNodeWithContentDescription("Close workspace").performClick()
            awaitNode(summary).assertIsDisplayed()
        }
    }

    @Test fun workingToPermissionToConfirmedReply() {
        val args = InstrumentationRegistry.getArguments()
        val thread = args.getString("zedlinkThreadId").orEmpty()
        assumeTrue(args.getString("zedlinkAcpReview") == "1" && thread.isNotBlank())

        ActivityScenario.launch(MainActivity::class.java).use {
            awaitNode(hasText("Shared") and hasClickAction()).performClick()
            awaitNode(hasTestTag("thread-$thread")).performClick()
            val nonce = UUID.randomUUID().toString()
            awaitNode(hasTestTag("prompt-field")).performTextInput("Check review $nonce")
            compose.onNodeWithContentDescription("Send").performClick()
            awaitNode(hasText("Working"))
            val transcript = compose.onNodeWithTag("chat-transcript")
            transcript.performTouchInput { swipeDown() }
            awaitNode(hasText("Waiting for you"))
            val jump = hasText("Review pending action")
            if (compose.onAllNodes(jump).fetchSemanticsNodes().isEmpty()) {
                transcript.performTouchInput { swipeDown() }
            }
            awaitNode(jump).performClick()
            val deny = hasText("Deny once") and hasClickAction()
            awaitNode(deny).performClick()
            val latest = hasText("Latest ↓", substring = true) and hasClickAction()
            if (compose.onAllNodes(latest).fetchSemanticsNodes().isNotEmpty()) {
                compose.onAllNodes(latest).onFirst().performClick()
            }
            awaitNode(hasText("Fixture decision received $nonce.", substring = true), 30_000)
                .assertIsDisplayed()
            compose.onNode(deny).assertDoesNotExist()
        }
    }
}
