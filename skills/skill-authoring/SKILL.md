---
name: skill-authoring
description: "Decides whether recurring work belongs in a Tool or an instruction Skill. Use when writing, validating, or publishing a MASC SKILL.md, or when a Keeper cannot find a published Skill."
---

# Skill authoring

## 1. Decide where the work belongs

| What is needed | Where it goes |
|---|---|
| A capability that does not exist yet, a schema, permission or typed error contract, or a call to an outside system | A Tool |
| A judgement at a fork, a known trap, or an order of steps that needs reading | An instruction Skill |
| Something the runtime already puts in the turn's first request (the current time arrives there as `[Temporal]`; a request after tool results does not repeat it) | Nothing |
| A procedure that steps around a tool or harness defect | No Skill. Fix the defect |

A Skill that works around a defect turns the defect into the documented way of working,
and the next author copies it. Fix the tool instead.

Prefer the direct tool for one call.

## 2. What the Keeper sees

`keeper_capability_search` shows the frontmatter `description`. The
`keeper_skill` Available list shows the name, and the description too when this
workspace lists descriptions. Choose a name that says what the Skill is for: it
may be all a Keeper reads before deciding to open it. The Keeper opens the body
with `keeper_skill`.
To pin the source and revision, pass `reference.identity` as `identity` and
`reference.content_revision` as `content_revision` from the Task reference or
capability search result.

If a published Skill is missing, check the candidate diagnostics in
GraphQL `Query.skills` and the Keeper's configured Skill names.

Write a description as what it does, then when to use it, with the words a Keeper
would have in mind first. Third person. At most 1024 characters. If a neighbouring
Skill or tool covers a nearby case, name it and say which case goes where. Quote a
YAML description that contains `:`, `#`, or a leading backtick.

## 3. Instruction body

- State the procedure's applicability and evidence, including the source revision
  and conditions that mattered. Before reusing a rule, check the current task,
  authoritative contract and tool schema. A past success does not override a later
  explicit instruction, a changed contract or a correction to its evidence.
- Describe repeatable decisions rather than preserving incidental lane setup,
  account names or a one-off stack size as universal prerequisites. For repository
  operations, point to the repository's current review and merge guide; do not
  freeze its API routes or approval policy from one historical run.
- Keep every file under 16,384 bytes (`Common.max_tool_result_wire_bytes`), references
  included. `keeper_skill` returns a longer file as a 4 KiB head-and-tail preview with a
  stored-result handle, and a reader who does not page through the rest works from the
  preview. Leave a few hundred bytes free. Put long material in `references/<file>.md`, one
  level below the Skill root, and say in the body when to read it. The Keeper reads
  it with `keeper_skill` and `file = "references/<file>.md"`.
- Give one default way to do the job, with the exception that leaves it. A menu of
  options moves the decision back to the Keeper.
- Give the reason for a rule instead of writing ALWAYS or NEVER. A reason also tells
  the Keeper when the rule does not apply.
- Keep a section of traps: what went wrong before and what to do instead.
- Cut what the model already knows. Ask of each sentence whether the Keeper would get
  the job wrong without it.
- Check a representative request, a nearby request outside the Skill's scope and
  an ambiguous case. Compare the chosen actions and outputs with the prior version
  when useful. Parser admission proves format validity, not correct selection or
  task completion; evaluate external actions only within the user's authorization.

## 4. Creating and editing

- Create a package in a writable source with the Skill editor in the TUI. Load the
  exact revision for editing in the TUI or the Dashboard.
- For Keeper authoring, write the proposed `SKILL.md` in the sandbox and export it
  with `keeper_artifact_transfer` (`action = "export"`). Pass the returned `artifact`
  sha256 and the proposed directory name as `package_id` to `keeper_skill_validate`.
  The document's frontmatter `name` must match that directory name.
- Send the same `package_id` and complete `SKILL.md` bytes as `source_text` to
  `keeper_skill_publish`, with a non-empty `evidence` list (Memory fact IDs, turn
  or tool call references). Compare `source.sha256` from validation with
  `source_sha256` from publication to confirm both calls used the same bytes.
  Publication creates the package in `project-agents` and republishes the
  catalog. Later turns can open the returned `reference`. A Keeper with a
  configured Skill list can discover the Skill when the list includes its name.
  An existing package in `project-agents` is refused as `package_already_exists`.
  `created_but_shadowed` means a package earlier in the catalog (usually in an
  earlier source) already declares the name: yours is written and published, but
  turns that list Skills by name see `winner`, and only a Task that pins your
  exact reference gets yours.
  `created_but_unpublished` means the file was written but the catalog was not
  republished. Operators delete published Skills through the editor.
- To change a Skill already in `project-agents`, a Keeper uses `keeper_skill_update`.
  Read the whole file with `keeper_skill` and `file = "SKILL.md"` (a plain read leaves
  out the frontmatter), take the revision from `keeper_capability_search`, and send
  `package_id`, `name`, `expected_content_revision`, the complete new `source_text` and
  `evidence`. If someone changed the file first, the refusal returns
  `current_source_text` and `current_content_revision`; redo the edit on that text.
  The tool edits no other source and neither creates nor deletes a package.
- Editor creation never overwrites an existing package. Saving an edit checks that the file
  still holds the revision you loaded, validates and writes the document, and
  republishes the workspace snapshot. `saved_but_unpublished`
  means the file changed but the snapshot did not; reload after publication recovers.
