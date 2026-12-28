---
rfc: "goal-proof-image-evidence"
title: "Capture selected Board images for Goal proof"
status: Draft
created: 2026-12-28
updated: 2026-12-28
author: be-sleepers
related: ["evidence-resolves-at-one-boundary-and-the-judge-reads-the-record"]
---

# Capture selected Board images for Goal proof

A Goal submitter can name a Board image today, but the Goal reviewer receives only the thread's attachment identifiers. A Task submission can already deliver the original image as model input. Give a Goal proof request the same ability for images explicitly selected from its Board evidence.

## Current path

At `dfee50d6312d492287095856e9d07e1413c4072f`, `parse_goal_evidence_refs` in `lib/workspace_goals.ml` accepts `board:` and `task:`. Its capture function has two callers, new proof submission and duplicate submission while a proof is pending. `lib/verification_collaboration_evidence.ml` captures Board JSON and primary Task rows. Task rows may describe past binary evidence but do not grant access to its body. The Goal review question binds the captured evidence to its request in `Verification_authority_tools.create_goal_review`. `Goal_verifier_worker.run` sends that request to the retained review loop. Task review already verifies and converts stored binary evidence to image input in `Completion_authority_agent.evidence_images_of_snapshot`.

## Proposed input and access

Add a typed `board-image:<post-id>:<attachment-id>` locator to the Goal `request_complete` evidence list. Require a matching `board:<post-id>` in the same list. The captured post or a comment visible to the Goal review audience must contain the exact attachment identifier. A mention in body text carries no authority. Apply the existing Goal Board audience and attachment-store access checks before capture. The first version only accepts durable, locally held PNG and JPEG originals. It introduces no verifier lookup by digest, path, URL or attachment ID and does not follow references through Task records.

Resolve images at submission, before accepting the proof. Use the existing per-image evidence byte limit. Bound the combined model input as well, including the encoding overhead. Set the first aggregate limit to accommodate ten images at the per-image cap, subject to provider input limits. Reject a request with an unavailable, malformed or oversize image before committing it. Persist the exact bytes and reference, media type, byte count and digest. Keep the body out of public Goal metadata and verdict projections.

Bind the image descriptors to the existing proof question under its Goal and request ID. On execution, resolve only the image bodies held by that request, verify the captured format, byte count and digest, and send them as image inputs with their references and sizes. Reload the same captured bytes on retry. A repeated pending submission of the same references observes the existing capture. A different selection cannot replace it. If a promised body cannot be read at dispatch, report an evidence failure before the model can issue a verdict. Existing requests and requests without image locators keep their current behavior.

## Implementation and verification

The first implementation change should cover one vertical path. Extend parsing and capture in `workspace_goals.ml` and `verification_collaboration_evidence.ml`, persist descriptors in the Goal verification record, and consume them through the retained Goal worker. Reuse the Task binary reader and image conversion where their request-scoped assumptions match. Keep Goal authority and storage decisions in the Goal submission and review paths. Leave operator previews and new verifier lookup tools outside this change.

- Submit a Board thread and a selected PNG or JPEG below 200,000 bytes through a test Goal. Capture the provider input and compare the decoded original bytes, reference and byte count with the fixture.
- Use ten selected images in one request to exercise combined input size. Check the aggregate and per-image boundaries.
- Prove that unselected and other-request images are absent from the provider input. Reject a locator on a different thread, an image outside the review audience and an ephemeral image.
- Change the live Board source after submission and retry the retained request. Compare the input with the first capture. Verify that missing or changed retained bytes produce an evidence failure.
- Exercise a legacy `board:` and `task:` request and the existing Task image path. Record the results in CI. Use an isolated Goal for the end-to-end check.
