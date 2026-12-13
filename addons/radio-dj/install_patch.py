"""Radio DJ installer support. This module is not shipped to the playback worker."""

import json
from pathlib import Path
import re
import tomllib

from mail_signal import listener_key


def installed_world(declaration, options, manifest):
    if declaration.get("enabled", True) is not True:
        raise ValueError("Radio DJ is disabled. Review the saved declaration before connecting it.")
    run = declaration.get("run_id")
    if not isinstance(run, str) or not run or re.search(r"[\s./:\x00-\x1f\x7f]", run):
        raise ValueError("The installed run_id cannot be addressed by Patchbay")
    keeper = options["--keeper"]
    # Keeper_id.Keeper_name and Common.keepers_root_store_dirnames.
    if (not re.fullmatch(r"[a-z0-9._-]{1,128}", keeper)
            or keeper in {".", "..", "tool_usage", ".shutdown-operations", ".configuration-removals"}):
        raise ValueError("The installed Keeper name cannot be addressed by Patchbay")
    # Patchbay invokes the package outside the DJ's turn. Even the DJ's own
    # webhook would make the installation private to that Keeper.
    if any(hook.get("identity") != {"kind": "installation"} for hook in declaration.get("webhooks", [])):
        raise ValueError("Patchbay needs installation identity on Radio DJ webhooks. Review the Keeper-owned installation.")
    world = manifest.get("world")
    tools = world.get("tools") if isinstance(world, dict) else None
    if (not isinstance(tools, dict) or tools.get("invocation") != "host_context"
            or not isinstance(tools.get("export"), list)):
        raise ValueError("Update Radio DJ to use Keeper tools with host_context before connecting it")
    return f"addon:{run}/radio-dj", world


def playback_patch(declaration, options, manifest):
    addon, world = installed_world(declaration, options, manifest)
    # Lane_webhook_binding.outbound_for_action gives a webhook precedence
    # over the package's local action with the same name.
    if any(hook.get("direction") == "outbound" and hook.get("action_id") == "radio_start"
           for hook in declaration.get("webhooks", [])):
        raise ValueError("An outbound webhook owns radio_start. Review the saved declaration before wiring playback.")
    actions = world.get("actions")
    contributions = manifest.get("contributions")
    if (not options.get("--patchbay") or not isinstance(contributions, list) or "act" not in contributions
            or not isinstance(actions, dict) or actions.get("tool") != "lane_act"
            or "radio_start" not in world["tools"]["export"]):
        raise ValueError("Apply the Radio DJ update with --patchbay before connecting playback")
    return f"""[patch]
name = "Radio DJ playback"
enabled = true
operator_authority = true

[[cables]]
id = "play-prepared-show"
from = "tool:radio_start.out.succeeded"
to = {json.dumps(f"{addon}.in.act:radio_start", ensure_ascii=False)}
wake = "now"
when = "any"
"""


def listener_patch(base: Path, declaration, options, manifest, standard):
    addon, world = installed_world(declaration, options, manifest)
    keeper = options["--keeper"]
    hooks = declaration.get("webhooks", [])
    listener = [h for h in hooks if h.get("id") == "listener"]
    outputs = world.get("outputs")
    if (listener != standard["webhooks"] or "--listener-wake-port" not in options
            or not all(name in world["tools"]["export"] for name in ("radio_inbox", "radio_reply"))
            or not isinstance(outputs, dict) or "mail" not in outputs):
        raise ValueError("Apply the Radio DJ update with --listener-wake-port before connecting listener mail")
    try:
        listener_key(base / ".masc", create=False)
    except FileNotFoundError:
        raise ValueError("Missing listener signing key. Review the installation with --listener-wake-port.") from None
    return f"""[patch]
name = "Radio DJ listener mail"
enabled = true
operator_authority = false

[[cables]]
id = "mail-to-host"
from = {json.dumps(f"{addon}.out.mail", ensure_ascii=False)}
to = {json.dumps(f"keeper:{keeper}.in.inbox", ensure_ascii=False)}
wake = "now"
when = "any"
"""


def check_conflicts(target: Path, patch: str):
    """Leave existing routing choices, including disabled cables, to the operator."""
    directory = target.parent
    if directory.is_symlink():
        raise ValueError("Use the Patchbay editor for a linked patches directory")
    if not directory.exists():
        return
    source = tomllib.loads(patch)["cables"][0]["from"]
    # Patchbay_signal.out_port_matches_fact includes this output in out.all.
    all_outputs = source.rsplit(".out.", 1)[0] + ".out.all"
    for path in directory.iterdir():
        if not path.name.endswith(".toml"):
            continue
        if path.is_symlink() or not path.is_file():
            raise ValueError(f"Cannot check {path.name}. Review it in Patchbay.")
        body = path.read_text(encoding="utf-8")
        if path == target:
            if body == patch:
                continue
            raise ValueError(f"{path.name} already exists. Review it in Patchbay.")
        try:
            cables = tomllib.loads(body).get("cables", [])
        except tomllib.TOMLDecodeError:
            raise ValueError(f"Cannot check {path.name}. Review it in Patchbay.") from None
        if not isinstance(cables, list) or not all(isinstance(c, dict) for c in cables):
            raise ValueError(f"Cannot check cables in {path.name}. Review it in Patchbay.")
        if any(c.get("from") in (source, all_outputs) for c in cables):
            raise ValueError(f"{path.name} already routes this output. Review it in Patchbay.")
