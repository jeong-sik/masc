"""Fish Audio Drama 3 through MLX Audio. It fills most of a Mac's memory, so it stays there only around its lines."""

import json
import re
import subprocess
import threading

# One piece of the weights at a time lets macOS hand over cached files before
# the next piece. All of them at once drove a busy 128 GB Mac to critical pressure.
LOAD_PIECE_BYTES = 500_000_000
BYTES_PER_GB = 1_000_000_000


# The local voice service logs exception types only, never the caller's text.
class MemoryEstimateUnavailable(ValueError):
    """The host did not return a usable memory estimate."""


class InsufficientVoiceMemory(ValueError):
    """The host reported less room than configured for this voice."""


def estimated_room_bytes() -> int:
    """Estimate free and potentially reclaimable file memory from one vm_stat snapshot."""
    try:
        report = subprocess.run(["/usr/bin/vm_stat"], capture_output=True, text=True, check=True, timeout=5).stdout
    except (OSError, subprocess.SubprocessError) as exc:
        raise MemoryEstimateUnavailable("Could not measure memory for this voice") from exc
    sizes = re.findall(r"page size of (\d+) bytes", report)
    if len(sizes) != 1 or int(sizes[0]) == 0:
        raise MemoryEstimateUnavailable("Missing or ambiguous vm_stat page size")

    def pages(label):
        values = re.findall(rf"^{re.escape(label)}:[ \t]+(\d+)\.[ \t]*$", report, re.M)
        if len(values) != 1:
            raise MemoryEstimateUnavailable(f"Missing or ambiguous vm_stat counter: {label}")
        return int(values[0])

    # vm_stat's "Pages free" excludes speculative reads. XNU counts those
    # in pageable external memory, reported here as "File-backed pages".
    return int(sizes[0]) * (pages("Pages free") + pages("File-backed pages"))


def load_model(weights):
    import mlx.core as mx
    from mlx.utils import tree_flatten
    from mlx_audio.tts.utils import load

    model = load(weights, lazy=True)
    piece, size = [], 0
    for _, array in tree_flatten(model.parameters()):
        piece.append(array)
        size += array.nbytes
        if size >= LOAD_PIECE_BYTES:
            mx.eval(piece)
            piece, size = [], 0
    mx.eval(piece)
    return model


def free_cache():
    import mlx.core as mx

    mx.clear_cache()


def load_drama(driver, collect):
    config = json.loads((driver.weights / "config.json").read_text())
    if config.get("model_type") != "fish_drama3":
        raise ValueError("Local MLX weights do not match the selected backend")
    lock = threading.Lock()
    model = release_timer = None

    def release():
        nonlocal model
        with lock:
            # A line that began while this waited for the lock has set a later timer.
            if threading.current_thread() is release_timer:
                model = None
                free_cache()

    def render(preset, text, lang):
        nonlocal model, release_timer
        with lock:
            # A failed load may have filled the allocator cache. A refused
            # line must leave its cleanup timer in place.
            if model is None and estimated_room_bytes() < driver.room_gb * BYTES_PER_GB:
                raise InsufficientVoiceMemory("Not enough estimated memory for this voice")
            if release_timer:
                release_timer.cancel()
            try:
                if model is None:
                    model = load_model(driver.weights)
                words = f"[{preset.style}] {text}" if preset.style else text
                return collect((chunk.audio, chunk.sample_rate) for chunk in model.generate(
                    text=words, ref_audio=str(preset.reference), ref_text=preset.transcript))
            finally:
                release_timer = threading.Timer(driver.idle_seconds, release)
                release_timer.daemon = True
                release_timer.start()

    return render
