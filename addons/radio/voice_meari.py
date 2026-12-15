"""Offline Korean Meari T2S ONNX models with a shared VITS vocoder and NPZ presets."""

import re

# Korean subset of the v2 phone vocabulary used by the T2S encoder.
_PHONES = {jamo: 324 + i for i, jamo in enumerate(sorted("ㄱㄴㄷㄹㅁㅂㅅㅇㅈㅊㅋㅌㅍㅎㄲㄸㅃㅆㅉㅏㅓㅗㅜㅡㅣㅐㅔ空停"))}
_PHONES.update({"!": 0, ",": 1, "-": 2, ".": 3, "?": 4, " ": 352})
_VOWELS = str.maketrans(dict(zip("ㅘㅙㅚㅝㅞㅟㅢㅑㅒㅕㅖㅛㅠ", "ㅗㅏ ㅗㅐ ㅗㅣ ㅜㅓ ㅜㅔ ㅜㅣ ㅡㅣ ㅣㅏ ㅣㅐ ㅣㅓ ㅣㅔ ㅣㅗ ㅣㅜ".split())))


def normalize_punctuation(text: str) -> str:
    clean = text.translate(str.maketrans({"…": ".", "。": ".", "！": "!", "？": "?", "，": ",",
                                       "—": "-", "–": "-", "/": ",", "·": " "}))
    return re.sub(r"[“”‘’\"'「」『』]", "", clean)


def load_meari(driver, pcm):
    from g2pk2 import G2p
    from jamo import h2j, j2hcj
    import numpy as np
    import onnxruntime as ort

    def session(path):
        opts = ort.SessionOptions()
        opts.intra_op_num_threads = 2
        opts.inter_op_num_threads = 1
        opts.add_session_config_entry("session.intra_op.allow_spinning", "0")
        return ort.InferenceSession(str(path), sess_options=opts, providers=["CPUExecutionProvider"])

    g2p = G2p()
    encoder, prefill, step = (session(driver.weights / f"t2s_{name}.onnx") for name in ("encoder", "prefill", "step"))
    cache_keys = [t.name for t in step.get_inputs()][2:]
    vocoder = session(driver.auxiliary / "vits.onnx")
    voices = {}
    for preset in driver.presets.values():
        with np.load(preset.reference, allow_pickle=False) as ref:
            voices[preset.reference] = {key: ref[key] for key in ("phones", "prompt", "spec", "sv")}

    def encode(text):
        symbols = j2hcj(h2j(g2p(normalize_punctuation(text)))).translate(_VOWELS)
        symbols = re.sub(r"([ㅇㄹ]ㅡㄹ )ㄹ", r"\1ㄴ", symbols)
        if any(c not in _PHONES for c in symbols):
            raise ValueError("Meari could not pronounce part of the line")
        return np.asarray([_PHONES[c] for c in symbols], np.int64)

    def predict(voice, target):
        phones = np.concatenate([voice["phones"], target])[None]
        enc = encoder.run(None, {"phones": phones, "bert": np.zeros((1, 1024, phones.shape[1]), np.float32)})[0]
        prompt = voice["prompt"][None].astype(np.int64)
        scores, *cache = prefill.run(None, {"x": enc, "prompt": prompt})
        codes = []
        rng = np.random.default_rng()
        # The final token is EOS. Use top-5 sampling with a short repetition penalty.
        for pos in range(min(390, len(target) * 4 + 90)):
            logits = scores[0].copy()
            if codes:
                recent = np.unique(codes[-20:])
                logits[recent] = np.where(logits[recent] > 0, logits[recent] / 1.25, logits[recent] * 1.25)
            if pos < 10:
                logits[-1] = -np.inf
            best = np.argpartition(logits, -5)[-5:]
            weights = np.exp((logits[best] - logits[best].max()) / 0.95)
            code = rng.choice(best, p=weights / weights.sum())
            if np.argmax(logits) == 1024 or code == 1024:
                return np.asarray(codes, np.int64)[None, None]
            codes.append(code)
            inputs = dict(zip(cache_keys, cache, strict=True))
            inputs["pos"] = np.asarray([prompt.shape[1] + pos], np.int64)
            inputs["token"] = np.asarray([[code]], np.int64)
            scores, *cache = step.run(None, inputs)
        raise ValueError("Meari did not finish the utterance")

    def render(preset, text, lang):
        if lang != "ko":
            raise ValueError("Meari only accepts Korean")
        voice = voices[preset.reference]
        target = encode(text)
        codes = predict(voice, target)
        audio = vocoder.run(None, {"text": target[None], "codes": codes, "refer": voice["spec"][None],
                                   "sv_emb": voice["sv"][None], "noise_scale": np.array(0.35, np.float32)})[0]
        return pcm(audio, 32000)

    return render
