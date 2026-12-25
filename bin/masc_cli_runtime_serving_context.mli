(** [masc runtime-serving-context]: the context window the selected Ollama or
    llama.cpp model is served with ({!Runtime_serving_context.observe}). *)
val cmd : int Cmdliner.Cmd.t
