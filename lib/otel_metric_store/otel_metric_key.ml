type label = string * string

let add_key_segment buf s =
  Buffer.add_string buf (string_of_int (String.length s));
  Buffer.add_char buf ':';
  Buffer.add_string buf s
;;

let metric_key name (labels : label list) =
  let buf = Buffer.create (String.length name + 32) in
  add_key_segment buf name;
  List.iter
    (fun (k, v) ->
       add_key_segment buf k;
       add_key_segment buf v)
    labels;
  Buffer.contents buf
;;

module Index = struct
  type t =
    { name : string
    ; labels : label list
    ; hash : int
    }

  (* Visit every label, even when several long series share a prefix. *)
  let hash_series seed name labels =
    List.fold_left
      (fun h (k, v) -> Hashtbl.seeded_hash (Hashtbl.seeded_hash h k) v)
      (Hashtbl.seeded_hash seed name)
      labels
  ;;

  let make name labels = { name; labels; hash = hash_series 0 name labels }

  let equal_label (k, v) (k', v') = String.equal k k' && String.equal v v'

  let equal a b =
    Int.equal a.hash b.hash
    && String.equal a.name b.name
    && List.equal equal_label a.labels b.labels
  ;;

  (* The default table can reuse work done before taking the store lock.
     A randomized table uses its own seed over the complete identity. *)
  let seeded_hash seed t =
    if Int.equal seed 0 then t.hash else hash_series seed t.name t.labels
  ;;
end
