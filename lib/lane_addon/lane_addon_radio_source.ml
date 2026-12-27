let environment =
  match Radio_source_generated.id, Build_commit_generated.commit_unix_ts with
  | Some id, Some at -> [| Printf.sprintf "MASC_RADIO_SOURCE=%s@%Ld" id at |]
  | None, (Some _ | None) | Some _, None -> [||]
