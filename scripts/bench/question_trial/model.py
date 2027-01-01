"""One isolated, offline model. Receives only actual Exact messages.
No access to case labels from the measurement process is required."""
import json
from pathlib import Path
import sys
import time

from llama_cpp import Llama, LlamaGrammar
from llama_cpp.llama_grammar import JSON_GBNF

llm = Llama(model_path=str(Path(sys.argv[1])), n_ctx=8192, n_batch=512, n_threads=4,
            n_threads_batch=4, seed=42, verbose=False)
grammar = LlamaGrammar.from_string(JSON_GBNF, verbose=False)

def as_text(content):
    if isinstance(content, str):
        return content
    return "".join(block["text"] for block in content if block["type"] == "text")

def infer(body):
    start = time.monotonic()
    text = "".join("<|im_start|>" + m["role"] + "\n" + as_text(m["content"])
                   + "<|im_end|>\n" for m in body["messages"])
    # Qwen3's non-thinking template. Identical across all requests.
    text += "<|im_start|>assistant\n<think>\n\n</think>\n\n"
    tokens = llm.tokenize(text.encode("utf-8"), add_bos=False, special=True)
    answer = llm.create_completion(prompt=tokens, temperature=0, repeat_penalty=1.0,
                                   max_tokens=192, grammar=grammar,
                                   stop=["<|im_end|>", "<|endoftext|>"])
    row = answer["choices"][0]
    return dict(raw=row["text"], finish=row["finish_reason"], usage=answer["usage"],
                elapsed=round(time.monotonic() - start, 3))

print("ready", flush=True)
for raw in sys.stdin:
    body = json.loads(raw)
    print(json.dumps(infer(body), ensure_ascii=False), flush=True)
