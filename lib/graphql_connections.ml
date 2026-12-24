module Schema = Gql_field_error.Schema
module Arg = Schema.Arg

(* ------------------------------------------------------------------------- *)
(* Relay Cursor Connections (https://relay.dev/graphql/connections.htm)      *)
(* ------------------------------------------------------------------------- *)

let page_info_typ = Graphql_relay_fields.page_info ()

let make_timed_id_key_codec ~prefix :
    (float * string) Graphql_relay_connection.key_codec =
  {
    prefix;
    encode_key =
      (fun (started_at, id) -> Graphql_relay_connection.encode_float_bits_hex started_at ^ ":" ^ id);
    decode_key =
      (fun raw ->
        match String.index_opt raw ':' with
        | None -> Error (Printf.sprintf "Missing %s cursor separator" prefix)
        | Some sep ->
            let hex = String.sub raw 0 sep in
            let id = String.sub raw (sep + 1) (String.length raw - sep - 1) in
            if String.length id = 0 then
              Error (Printf.sprintf "Empty %s cursor id" prefix)
            else
              (match Graphql_relay_connection.decode_float_bits_hex hex with
               | Error _ as err -> err
               | Ok started_at -> Ok (started_at, id)));
    equal_key =
      (fun (t1, id1) (t2, id2) ->
        Float.compare t1 t2 = 0 && String.equal id1 id2);
    compare_key =
      (fun (t1, id1) (t2, id2) ->
        match Float.compare t2 t1 with
        | 0 -> String.compare id2 id1
        | order -> order);
  }

let map_connection_nodes (f : 'a -> 'b)
    (conn : 'a Graphql_relay_connection.connection) :
    'b Graphql_relay_connection.connection =
  {
    conn with
    edges =
      List.map
        (fun (e : 'a Graphql_relay_connection.edge) ->
          { Graphql_relay_connection.node = f e.node; cursor = e.cursor })
        conn.edges;
  }

let make_connection_typ ~prefix ?total_count_doc
    (node_typ : (Graphql_request_context.ctx, 'a option) Schema.typ) :
    (Graphql_request_context.ctx, 'a Graphql_relay_connection.connection option) Schema.typ =
  let edge_typ = Graphql_relay_fields.edge ~prefix node_typ in
  Schema.obj (prefix ^ "Connection")
    ~fields:
      (Graphql_relay_fields.counted_fields ?total_count_doc ~edge_typ
         ~page_info_typ ())

(* A registry can break timestamp ties by registration sequence. That
   sequence is absent from the cursor, so use the codec's order on both
   sides of an eviction. Reuse snapshots already in cursor order. *)
let in_cursor_order ~(codec : 'k Graphql_relay_connection.key_codec) ~key_of items =
  let rec ordered previous = function
    | [] -> true
    | node :: rest ->
        let key = key_of node in
        codec.compare_key previous key <= 0 && ordered key rest
  in
  match items with
  | [] -> []
  | node :: rest ->
      if ordered (key_of node) rest then items
      else List.stable_sort (fun a b -> codec.compare_key (key_of a) (key_of b)) items

let keyset_connection_field ~doc ~name ~codec ~key_of ~map_node
    ~(conn_typ : (Graphql_request_context.ctx, 'b Graphql_relay_connection.connection option) Schema.typ)
    ~(items : 'src -> 'a list) : (Graphql_request_context.ctx, 'src) Schema.field =
  Schema.io_field ~doc name
    ~typ:(Schema.non_null conn_typ)
    ~args:
      Arg.
        [ Arg.arg "first" ~typ:Arg.int
        ; Arg.arg "after" ~typ:Arg.string
        ; Arg.arg "last" ~typ:Arg.int
        ; Arg.arg "before" ~typ:Arg.string
        ]
    ~resolve:(fun _ (src : 'src) first after last before ->
      Graphql_relay_connection.slice_by_key ~codec ~key_of ?first ?after
        ?last ?before (in_cursor_order ~codec ~key_of (items src))
      |> Result.map (map_connection_nodes map_node)
      |> Result.map_error Gql_field_error.failed)

let task_history_connection_typ =
  Graphql_task_history.connection_typ ~page_info_typ
