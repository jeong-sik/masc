"""VoXtream3 CPU/GGUF with explicitly installed Mimi and ReDimNet2 weights."""

import json


def load_voxtream(driver, collect):
    import redimnet2
    import torch
    from voxtream import generator
    from voxtream.config import SpeechGeneratorConfig
    from voxtream.utils.generator import setup
    from voxtream.utils.generator.helpers import text_generator

    torch.set_num_threads(2)
    config = SpeechGeneratorConfig(**json.loads((driver.auxiliary / "generator.json").read_text()))
    config.model_repo = str(driver.weights)
    config.gguf = True
    config.gguf_dir = str(driver.weights)
    config.cpu_threads = 2
    config.cache_prompt = config.enhance_prompt = config.apply_vad = False
    rates = json.loads((driver.auxiliary / "speaking_rate.json").read_text())

    def local_mimi(repo, name, **kwargs):
        if (repo, name) != (config.mimi_repo, config.mimi_name):
            raise ValueError("Unexpected download requested")
        return str(driver.weights / "mimi.safetensors")

    def local_encoder(config, device, dtype):
        data = torch.load(driver.weights / "redim.pt", map_location="cpu", weights_only=True)
        encoder = redimnet2.ReDimNet2Wrap(**data["model_config"])
        encoder.load_state_dict(data["state_dict"], strict=True)
        return encoder.to(device, dtype=dtype).eval()

    # The upstream constructor otherwise tries Hub downloads and torch.hub.
    # Scope these two resolvers to construction in this single-model process.
    download, encoder = setup.hf_hub_download, generator.load_speaker_encoder
    try:
        setup.hf_hub_download, generator.load_speaker_encoder = local_mimi, local_encoder
        model = generator.SpeechGenerator(config, rates)
    finally:
        setup.hf_hub_download, generator.load_speaker_encoder = download, encoder

    prompts = {p.reference: model.encode_prompt(p.reference, enhance_prompt=False, apply_vad=False)
               for p in driver.presets.values()}

    def render(preset, text, lang):
        stream = model.generate_stream(prompt_audio_path=preset.reference, text=text_generator(text),
                                       language=lang, prompt_encoding=prompts[preset.reference])
        return collect((part, config.mimi_sr) for part, _ in stream)

    return render
