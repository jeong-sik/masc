type t =
  { execution_id : string
  ; actor : string
  ; runtime_id : string
  ; response_id : string
  ; provider_id : string
  ; model_id : string
  ; tool_use_id : string
  ; provider_turn : int
  ; source_tool_use_ordinal : int
  }

let make ~execution_id ~actor ~runtime_id ~response_id ~provider_id ~model_id ~tool_use_id ~provider_turn ~source_tool_use_ordinal =
  let fields = [ "execution_id", execution_id; "actor", actor; "runtime_id", runtime_id
    ; "response_id", response_id; "provider_id", provider_id; "model_id", model_id; "tool_use_id", tool_use_id ] in
  match List.find_opt (fun (_, value) -> String.trim value = "") fields with
  | Some (name, _) -> Error ("runtime response identity has no " ^ name)
  | None when provider_turn < 0 -> Error "runtime response identity has a negative provider turn"
  | None when source_tool_use_ordinal < 0 -> Error "runtime response identity has a negative source ToolUse ordinal"
  | None -> Ok { execution_id; actor; runtime_id; response_id; provider_id; model_id; tool_use_id; provider_turn; source_tool_use_ordinal }

let to_yojson value =
  `Assoc [ "execution_id", `String value.execution_id; "actor", `String value.actor
    ; "runtime_id", `String value.runtime_id; "response_id", `String value.response_id
    ; "provider_id", `String value.provider_id; "model_id", `String value.model_id
    ; "tool_use_id", `String value.tool_use_id; "provider_turn", `Int value.provider_turn
    ; "source_tool_use_ordinal", `Int value.source_tool_use_ordinal ]

let of_yojson json =
  let open Result.Syntax in
  let* fields = Json_decode_fields.object_fields ~context:"runtime response identity"
    ~required:[ "execution_id"; "actor"; "runtime_id"; "response_id"; "provider_id"; "model_id"; "tool_use_id"
      ; "provider_turn"; "source_tool_use_ordinal" ] json in
  let field name = match List.assoc name fields with
    | `String value -> Ok value
    | _ -> Error ("runtime response identity has no string " ^ name) in
  let* execution_id = field "execution_id" in
  let* actor = field "actor" in
  let* runtime_id = field "runtime_id" in
  let* response_id = field "response_id" in
  let* provider_id = field "provider_id" in
  let* model_id = field "model_id" in
  let* tool_use_id = field "tool_use_id" in
  let integer_field name = match List.assoc name fields with
    | `Int value -> Ok value
    | _ -> Error ("runtime response identity has no integer " ^ name) in
  let* provider_turn = integer_field "provider_turn" in
  let* source_tool_use_ordinal = integer_field "source_tool_use_ordinal" in
  make ~execution_id ~actor ~runtime_id ~response_id ~provider_id ~model_id ~tool_use_id ~provider_turn ~source_tool_use_ordinal
