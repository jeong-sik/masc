# Dashboard

[한국어](dashboard.ko.md)

To return to a running workspace, use the directory that contains `.masc/`.
If the server is stopped, run `masc start --base-path /path/to/your/workspace`
in a separate terminal first.

```sh
masc dashboard --base-path /path/to/your/workspace
```

The command signs you in as the local operator on the host. If the browser
stays closed, open the printed single-use link in Chrome or Firefox within
two minutes. Press **⌘K** or **Ctrl+K** to find a screen or action.
Available menus depend on your permissions.

| I want to… | Open |
| --- | --- |
| See who is working or follow a signal | **Lanes → Workflows** |
| Connect a worker or open a studio | **Lanes → [Add-ons](#add-ons)** |
| Plan work, review submissions or answer an approval | **Work → Goals, Tasks, Schedules, Inbox** |
| Inspect Candle rewards | **Work → Candle** |
| Review issues and pull requests from connected services | **Keepers → Connector Timeline** |
| Continue a conversation or inspect a Keeper’s memory | **Keepers → Chat, Memory** |
| See the Keeper’s files, activity or received prompts | **Keepers → Workspace** |
| Change its portrait, instructions or sandbox | **Keepers → Portrait & Candle, Settings** |
| Read discussions, [published files](../design/report-artifacts.md#user-flow) or shared knowledge | **Knowledge → Board, Wiki, Artifacts, Shared Memory, Skills** |
| [Export a shared draft to HWPX (Korean guide)](draft-hwpx-export.ko.md) | **Knowledge → Artifacts → 공동 편집 (Draft) → 내보내기 (Export) → HWPX** |
| [Edit an Excel attachment in the dashboard (Korean guide)](excel-editing.ko.md) | An `.xlsx` attachment → **엑셀 편집 (Edit Excel)**; needs a separate ONLYOFFICE Docs server |
| [Save a published artifact as PDF, Hangul or Word (Korean guide)](artifact-export.ko.md) | **Knowledge → Artifacts → 내보내기 (Export)** |
| Check usage, quotas, tools, sandboxes or logs | **Observability → Pulse, Usage & Quotas, Tools, Infra** |
| See which account will answer next | **[Models](#models) → Model Orders & Accounts** |
| Register a repository | **Settings → Git repositories** |
| Manage personal models or tokens | **Account & Members → My Account** |
| [Choose a picture or share a palette](#themes-and-palettes) | **Theme** in the top bar |

In **Lanes → Workflows**, the list is the starting view. On a wide screen,
**그림 선택** lets you see the same activity as a picture. A narrow window
shows the list and keeps your saved choice for when you widen it.

Use **필터** beside the picture picker to hide flows or Goals, show only your
selection, or focus on Keepers, groups and activity. A flow card also offers
**이것만 보기** (show only this flow) and **숨기기** (hide). Your browser remembers
the selection per account and workspace. Filters leave execution unchanged.

The Goal filter follows signals through gates and switches to the recipient.
A shared connection stays visible until you hide all its Goals. If it also carries
signals without a Goal, it stays visible. Delivery totals cover visible connections.
Clear filters with **×** beside **필터** to edit connections in the picture.
You can still undo an edit you saved just before filtering.

<p align="center">
  <img src="../assets/workflows-quiet.png" width="49%" alt="Still landscape shows the album workflow’s destinations in their configured order, starting with moon.">
  <img src="../assets/workflows-lodge.png" width="49%" alt="Midnight Lodge shows the same deliveries with tide first because it refused one.">
</p>

*Two views of the same `album` workflow. Still landscape lists destinations
in their configured order. Midnight Lodge puts `tide` first because the
receiver refused a delivery. Open the flow in [Patchbay](#patchbay) to trace it.*

## Themes and palettes

Open **Theme** (the palette icon) in the top bar. Your browser remembers
your choice. You can keep **Still landscape** on the dashboard and use
**Chat picture → Midnight Lodge** to look into a failed Keeper turn.
Choose **Dashboard theme** in that chat to follow the dashboard again.

<p align="center">
  <img src="../../dashboard/src/styles/looks/quiet/panorama.svg" width="32%" alt="Still landscape, sunrise over misty green hills">
  <img src="../../dashboard/src/styles/looks/dusk/panorama.svg" width="32%" alt="Afterglow, a crescent moon above a lake at dusk">
  <img src="../../dashboard/src/assets/illustrations/lodge.svg" width="32%" alt="Midnight Lodge, red curtains framing a cabin in the woods">
</p>

Each picture gives you a different bookmark in a workspace Keeper chat.
The button appears only when the chat shows a matching entry. Select it
to jump there without losing your draft.

- **Still landscape** takes you to the last message from you or the Keeper.
- **Afterglow** finds a pending or streaming reply.
- **Midnight Lodge** finds the latest error, retry, or interrupted connection.

To keep the artwork and change the colors, open **Theme → My palettes → Create palette**.
Give it a name and a unique ID, choose a base theme, and preview the background,
panel, text, accent, and button colors.

- **Save and apply** keeps the palette in this browser.
- **Download JSON** lets you share it without changing your theme. The recipient
  opens the file under **My palettes → Import palette**.
- **Download schema** gives you the [file format and examples](../../dashboard/CSS-ARCHITECTURE.md#palette-files) for your editor.

**Building a plug-in?** Shared cards and buttons follow the theme automatically.
For custom elements and HTML previews, see the [plug-in styling guide](../../dashboard/CSS-ARCHITECTURE.md#styling-a-plug-in).

## Patchbay

A cable connects an event output to an input. For example, a new Task can
wake one builder. When the builder submits the result, a second cable sends it
to one reviewer, excluding the author.

Try **Lanes → Workflows → Patchbay 실습 ↗ → 완성 예시** (completed example).
You can also open `#/lanes?view=patchbay&practice=example` in your dashboard.
Select **신호 다시 보기** to replay the signal. Practice saves nothing and wakes
no Keepers.

<p align="center">
  <img src="../assets/readme/desktop-patchbay.png" width="880" alt="Two orange cables in Patchbay practice. A new Task goes to one builder, then the builder’s submission goes to a reviewer.">
</p>

For a live workflow, open **Patchbay**, pick the two ports, preview the route
and save. Inspect a cable’s history to see which events passed and why others
were held.

**When does a Keeper wake up?** The cable’s [`wake` setting (Korean)](patchbay-walkthrough.md#keeper에게-전달하는-시점)
controls when to request a turn after queuing an event. `now` requests one
immediately. `at_tick` waits for the next tick, or requests a turn immediately
if ticks are off. `carry` leaves the event for the next turn. A named Add-on
output wired directly to one Keeper’s inbox also supports `steer`. It requests
a turn immediately and gives the event preview priority in the next MASC
tool result of a running turn.

Connect GitHub's `pull_request` webhook directly to an inbound `github_v1`
connection. Choose actions, repository and draft status in
[`deliver_when`](lane-webhooks.md#deliver-only-some-events).
Choose the receiving Keeper and wake mode in Patchbay. Set
[`turn_context`](lane-webhooks.md#choose-what-a-keeper-receives)
to pass selected fields or compare the received commit with the current
state of a public GitHub.com PR before the Keeper reads the request.
[Trace a PR delivery (Korean)](keeper-review-wake.md) by its
`X-GitHub-Delivery` ID to check which turn received it and which reviews
GitHub recorded for that commit.

<details>
<summary>Follow an approval or a request for changes through the IT template</summary>

Choose **서버 템플릿** in practice (`practice=it-studio`). The shipped
`preset-it-studio` sends submissions to code review. A request for changes
returns to the original author. An approval can reach the deployment group
only when it has an idle Keeper. Select an output to highlight possible paths.

<p align="center">
  <img src="../assets/patchbay-practice-it-studio.png" width="960" alt="The IT practice template branches after review. Changes go back to the author and approved work passes through an availability check before reaching the deployment group.">
</p>

</details>

<details>
<summary>More routes for webhooks, schedules, tool failures and reviews</summary>

<p align="center">
  <img src="../assets/patchbay-flow.svg" width="960" alt="Patchbay diagram. Events on the left are outputs including a webhook, a schedule tick, a tool failure and a submitted Task. Cables carry them into a Keeper's inbox with the wake values now, at_tick or carry, or into one member of a responder group and of a reviewer group. The Keepers' turns produce results on the right: a Task submitted with evidence, a new Board post and the end of the turn. A dashed line returns from the results to the events, because results can be patched again.">
</p>

| Output | Input | Result |
| --- | --- | --- |
| A [Radio script](../../addons/radio/README.md) submission | Dedicated reviewer or rotation group | Return revision notes to the author and schedule approved speech with its track. |
| A signed [Webhook Add-on](lane-webhooks.md) event | Keeper inbox | Wake the Keeper immediately or carry context into its next turn. |
| A Task submitted by the builders group | One member of a reviewer group, idle members first | Hand off review while excluding the author. |
| A [tool failure](../examples/patches/02-tool-failure-tapout-and-carry.toml) | One member of a responder group | Wake an idle responder, or queue on one member when all are busy. |
| A schedule tick with `delivery = "patchbay"` | Inbox of the scheduled Keeper | Route recurring schedules through a visible cable. |
| A Task submission or panel deliberation result | Webhook Add-on's `send` action | Deliver the outcome to an operator-configured HTTPS endpoint. |

For a multi-model review, a panel can send its answers to a judge. Tool hooks
report events without making the recipient run the same tool.
[See the routing examples](patchbay-walkthrough.md),
[install the Webhook Add-on](lane-webhooks.md#install-the-webhook-lane)
or [check duplicate webhook delivery](lane-webhooks.md#check-a-retry).

</details>

## Models

An **account** is a login, an API key or a local endpoint. A service such as
Codex can have several accounts. A workspace Keeper follows an **order** of
steps, each naming a service and a model. List a model once, even if two accounts
can serve it.

<p align="center">
  <img src="../assets/readme/desktop-models-en.png" width="960" alt="Model Orders &amp; Accounts. Six Keepers use main, where Claude Code is resting and Codex is next. Two use review, which starts with GLM. The Codex service has Studio and Second accounts.">
</p>

- **`dawn` follows `main`.** Claude Code is resting until the time shown, so
  Codex is next. With **From account 1** selected, MASC tries Studio, then
  Second. If neither can answer, the next step is GLM.
- **`moon` follows `review`.** Its first step is GLM. Type `moon` in search to
  find the order.
- **If a call fails after a tool has run**, MASC ends the turn. Replaying it
  on another account could run the same tool twice.
  See [when MASC tries another account](models.md#who-is-called-and-when-the-next-one-is).

Workspace administrators can change shared orders under **Models** or with
`Ctrl+L` in the terminal. Both screens and `masc setup` use
`.masc/config/runtime.toml`. Saves apply from the next turn.

<details>
<summary>Connect accounts, edit orders and undo changes</summary>

- Choose **Connect a model account** to add another CLI login, key, Ollama
  server or OpenAI-compatible endpoint. For a personal connection, open
  **Account & Members → My Account → My Model Accounts**. A personal Keeper
  uses the model its owner chose for that account.
- Press `/` to search. To set a model, effort and context window, enter them
  on one line, such as `sol high 200k`. The smallest window in an order limits
  how much context every step receives.
- Move a Keeper to an order, set one order for all Keepers, replace a model
  everywhere or remove unused orders. The editor flags missing accounts,
  unknown context sizes and unsupported effort settings before saving.
- **Undo** and **Redo** work one save at a time. Disconnecting an account
  requires confirmation and cannot be undone.
- For automation, see [`masc models` commands](models.md#from-the-command-line)
  and the [runtime settings reference](../RUNTIME-TOML-REFERENCE.md).

</details>

### Connect your first account

In **Connect a model account**, search for your service. Sign in through
the browser, paste a key or enter a server address, depending on the service.
The options depend on your workspace and host. Once the new `main` order
appears, open **Lanes → Workflows → Patchbay** and select **+ Keeper 만들기**.

<p align="center">
  <img src="../assets/models-first-connection.png" width="760" alt="The first connection screen lists browser sign-in, API key and local server options.">
</p>

[Choosing a model connection](../INSTALL.md#choosing-a-model-connection)

## Add-ons

Open **Lanes → Add-ons** to register a package and choose what it can read.
Each package has its own prerequisites. For example, [Design Studio](design-studio.md)
needs Node.js and Chrome or Chromium on the server.

Ask a Keeper for two versions of a schedule card. Put a draft next to its
reference, select the time and leave a note on that element. Once you choose
a version, open it and press **코드 받기**. Pick web, React, iOS, Android,
React Native or Flutter to see the lines to copy into your project, and inspect
individual files, including React components, CSS and design tokens when present.

<p align="center">
  <img src="../assets/design-studio.png" width="960" alt="Design Studio compares a local league schedule with a draft. Selecting the 2 pm heading shows its font size, colors, contrast and dimensions alongside feedback controls.">
</p>

| Try | What you can do |
| --- | --- |
| [Operator Quiz](operator-quiz.md) | Choose source material, answer questions about changes and review missed answers against the cited passages. |
| [Music Studio](../../addons/music-studio/README.md) | Edit a MIDI project, compare parts in the [score](MUSIC-STUDIO-SCORE.md) and work with [GP notation and TAB](MUSIC-STUDIO-GP.md). |
| [Radio](../../addons/radio/README.md) | Configure your own station, route scripts for review and schedule approved segments. |
| [Mac apps](mac-apps.md) | Ask a Keeper to click through the app that you have just built. It leaves the app in the background, does several steps and shows the screen in between and at the end. An install on a Mac brings it, and only the Keepers that you turn it on for can use it. |

<details>
<summary>Review a missed quiz question with its source</summary>

Choose the material and the models for writing and grading questions.
When a Wiki page changes after the quiz, you can still compare your answer
with the passage cited when the question was written.

<p align="center">
  <img src="../assets/operator-quiz.png" width="880" alt="Operator Quiz review shows the previous answer, the criterion, the explanation and the passage from the Wiki version used for the question.">
</p>

</details>

To build your own, [connect two small workers](lane-addon-first.md)
and check the [Add-on interface](lane-addon-interface.md).
