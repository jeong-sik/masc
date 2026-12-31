# Thinking Machines Tinker & Inkling Integration Guide (experimental)

This integration is **experimental**. Nothing calls it until you connect an account. Live inference depends on an external service and is billed. Offline tests and dry-runs do not establish live-service compatibility or checkpoint quality.

MASC integrates with **Thinking Machines Lab's Tinker API** (`https://tinker-docs.thinkingmachines.ai/tinker/`) and the **Inkling** model family (`thinkingmachines/Inkling-2-Small`, `thinkingmachines/Inkling`, `Qwen/Qwen3.8-27B`, `zai-org/GLM-5.3-Flash:peft:262144`) using **loose coupling**: the AGENT_CORE catalog (`packages/agent_core/models.toml`) has the `tinker` provider row and the `thinkingmachines/Inkling-2-Small` model row, and `config/model-services.toml` says how an account of it is reached, over the existing `openai-compatible-http` protocol. No OCaml code changes. MASC does not train models.

---

## 1. Enabling Tinker & Inkling Inference

The catalog row is the only place the model's facts are written: its window, its reasoning ladder, and what the endpoint does with `response_format`, tool choice and images. The account and the steps that call it repeat none of those facts.

### Step 1: Set `TINKER_API_KEY`

Set the key in the environment of the MASC server process, through its service manager or the shell that starts it. Exporting it in another terminal does not update an already running server. The TOML stores only the variable name; do not paste the key into configuration or commit it.

```bash
export TINKER_API_KEY="tml-..."
```

### Step 2: Connect the account

```bash
masc setup --base-path <workspace> --connect tinker
```

Put the path of your workspace for `<workspace>`. If a default workspace is recorded,
you can leave `--base-path` out anywhere except in the folder of another workspace.
In the folder of a workspace that is not recorded, add `--base-path .`.

The account takes its key from the variable, and Inkling-2-Small goes behind the steps of the default order. Setup then asks it one short question, which is billed. The **Models** screen connects it too. There you can paste the key instead, and it is kept in a private file. `runtime.toml` then holds the account and a step that calls it:

```toml
[providers.tinker]
display-name = "Tinker"
protocol = "openai-compatible-http"
endpoint = "https://tinker.thinkingmachines.dev/services/tinker-prod/oai/api/v1"
connect-timeout-s = 1200.0
exact-body-timeout-s = 1200.0
max-concurrent = 4

[providers.tinker.credentials]
type = "env"
key = "TINKER_API_KEY"

[runtime.orders.main]
steps = [
  # the steps that were there, and then
  { service = "tinker", model = "thinkingmachines/Inkling-2-Small", effort = "high" },
]
```

Do not describe the model again under `[runtime.services.tinker.models]`. An `accepted-reasoning-efforts` there replaces the catalog ladder, so a copied ladder that lists `none` brings back the value the row leaves out.

The catalog declares the following inference behavior.

| Fact | Row | What a request sees |
| --- | --- | --- |
| Window | 1,048,576 tokens, prompt plus `max_tokens` | MASC sends an exact-output request to this row without counting its tokens. The pre-dispatch window check runs only for a row with a `serving_constraint`, and this row has none. The endpoint answers an overflow with HTTP 400 and `{"detail": ...}`, and an internal job moves to its next model. The provider documents this as the sampling limit for the base model. |
| Reasoning ladder | `minimal`, `low`, `medium`, `high`, `xhigh` | `none` is refused before dispatch. The endpoint accepts it, but the model still reasoned on long prompts. An omitted effort means 0.9. Reasoning arrives on `reasoning_content` and is billed as completion tokens. |
| `response_format` | Neither JSON mode nor native schema | The endpoint answers 200 to `json_schema` and `json_object` and applies neither. A provider-schema request is refused before dispatch. |
| Tool choice | Tool calls, `required`, parallel calls | A named `tool_choice` is refused before dispatch, because it is neither documented nor measured. |
| Image input | Not declared | An image is replaced by a text block naming what was dropped. The model page lists vision, but the OpenAI-compatible page documents no image input. |

### Step 3: Choose who calls it

Keepers on the default order call the step when the ones before it do not answer. To give the model to some Keepers only, take the step out of that order, put it into an order of its own, and assign those Keepers to it. Save on the **Models** screen or through the server's runtime configuration editor. After a disk-only edit, restart MASC.

### Using Inkling-2-Small for an internal job

An internal job calls a model of a catalog provider row. The model needs a catalog row of its own or, without one, capabilities stated in runtime.toml. Inkling-2-Small has its row. A `tinker://` checkpoint can do a job only when runtime.toml states the five facts a job needs: `max-context`, and `accepted-reasoning-efforts`, `supports-response-format-json`, `supports-structured-output` and `max-output-tokens` in its capabilities block (next section). The provider preset does not stand in for any of these five; the rest of what such a request reads describes the provider's API and follows the preset unless stated. A save refuses a job's step on a checkpoint that leaves one of the five out, and names the keys to write. Every job MASC ships asks for JSON syntax: the schema travels in the prompt, and MASC parses and validates the reply before accepting it. The missing structured output does not keep the row from doing these jobs.

A job without steps of its own follows the default order, this step included. To choose for one job, add the step to `steps` in `[runtime.exact_output_lanes.<job>]` and save. The step states the `effort`. The job's `max_output_tokens` covers both reasoning and the answer. Without one, the provider chooses its default.

### Hot-Swapping a Fine-Tuned Checkpoint (`tinker://...`)

When `save_weights_for_sampler` produces a checkpoint URI, a step can name it as its model, without a separate inference server. A `tinker://` URI has no catalog row, so only the `openai_chat` preset of the `tinker` provider row answers for it, and that preset claims structured output and no reasoning. Describe the checkpoint under `[runtime.services.tinker.models."<uri>"]`. Its `max-context`, `tools-support`, `streaming` and `thinking-support` and every key of its capabilities block override the preset; `max-context` and `tools-support` are required, and an unwritten `streaming` overrides the preset as `true`. An unstated capabilities key keeps the preset's value, except media input, which stays off.

An internal job needs four more of the keys, in the capabilities block: `accepted-reasoning-efforts`, `supports-response-format-json`, `supports-structured-output` and `max-output-tokens`. The rest of what an exact request reads describes the provider's API and follows the `openai_chat` preset unless stated. Of those, `thinking-support` on the model table and `thinking-control-format` and `supports-system-prompt` in the block have keys; the schema dialect, document input and the endpoint's behaviour without a reasoning control have none.

The example uses an explicit output ceiling for the checkpoint. Each exact request takes its output budget from the job. Measure the checkpoint’s sampling window, including prompt and output, and use that value for `max-context`. The packaged base model samples up to 1,048,576 tokens. A training context limit gives no sampling limit for a specific checkpoint. Use the 400,000-token example only after verifying that the checkpoint serves at least that much.

```toml
[runtime.services.tinker.models."tinker://<run-id>:train:0/sampler_weights/<step>"]
max-context = 400000
tools-support = true
thinking-support = true
streaming = true

[runtime.services.tinker.models."tinker://<run-id>:train:0/sampler_weights/<step>".capabilities]
thinking-control-format = "reasoning-effort-default-on"
accepted-reasoning-efforts = ["minimal", "low", "medium", "high", "xhigh"]
reasoning-streaming-format = "delta:reasoning_content"
supports-tool-choice = true
supports-required-tool-choice = true
supports-parallel-tool-calls = true
supports-named-tool-choice = false
supports-response-format-json = false
supports-structured-output = false
supports-image-input = false
supports-multimodal-inputs = false
max-output-tokens = 32768

[runtime.exact_output_lanes.librarian_exact]
steps = [
  { service = "tinker", model = "tinker://<run-id>:train:0/sampler_weights/<step>", effort = "high" },
]
max_output_tokens = 32768
```

A `tinker://` model still needs an account of the service with access to that checkpoint.

### Activation requirements and failure symptoms

- Inference requires an account that is on, a step of an order or a job that names the model, network access and a valid key in the server environment. Server startup does **not** ask the account anything.
- An unset or blank `TINKER_API_KEY` is refused before request dispatch with `Required provider credential is unavailable`. A rejected key or an account without model/checkpoint access fails on the actual inference call, or on the short question of setup, with the upstream authentication response (normally HTTP 401 or 403). Do not interpret successful TOML loading or server startup as live authentication proof.

---

## 2. Disabling or Removing the Integration

### Stop inference

Disconnect the account on the **Models** screen together with the steps that call it. To do it by hand, take every step of `tinker` out of the orders and the jobs, and remove `[providers.tinker]`, the tables under it and `[runtime.services.tinker]`. Save through the server editor, or restart after a disk-only edit. A step whose account is gone does not answer, so removing only `[providers.tinker]` is not a clean disable.

Remove `TINKER_API_KEY` from the service environment only when no remaining Tinker consumer needs it. TOML edits do not delete remote training runs or `tinker://` checkpoints; manage those through Tinker separately.

---

## 3. Model selection and pricing

Use the provider’s [Models & Pricing](https://tinker-docs.thinkingmachines.ai/tinker/models/models_and_pricing/) table for current model availability, training limits, sampling limits and prices. Check `save_weights_external` support before selecting a model for portable checkpoints.
