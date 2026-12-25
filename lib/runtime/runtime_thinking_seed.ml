type t =
  { thinking_enabled : bool option
  ; preserve_thinking : bool option
  }

let absent = { thinking_enabled = None; preserve_thinking = None }

let of_model (model : Runtime_schema.model_spec) =
  { thinking_enabled = Runtime_schema.thinking_request model
  ; preserve_thinking = model.preserve_thinking
  }
;;

let enable_thinking seed ~undeclared =
  match seed.thinking_enabled with
  | Some _ as declared -> declared
  | None -> undeclared
;;

let apply seed (config : Llm_provider.Provider_config.t) =
  { config with
    enable_thinking = enable_thinking seed ~undeclared:config.enable_thinking
  ; preserve_thinking = seed.preserve_thinking
  }
;;
