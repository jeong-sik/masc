(* #39331 milestone B: the kept vision store has no size cap by design --
   [#38634] P1-1 puts checkpoint- and upload-referenced handles at the
   [<keeper>.vision] root with pruning off, because a size-based eviction
   there deletes handles the durable record still points at. The growth the
   #39331 measurement blamed on this store is un-referenced kept files: an
   eviction that stored an image the model never got to read, or a kept
   image whose referencing turns are gone.

   [frames/] is not in scope: it has its own size-capped retention (#38634). *)

type error = Reference_sweep.error
type report = Reference_sweep.report

let error_to_string = Reference_sweep.error_to_string ~store:"kept vision store"

let run ~consumer_paths ~dir =
  Reference_sweep.run
    ~snapshot:"kept-candidates.json"
    ~is_entry:String_util.is_lowercase_sha256_hex
    ~is_live:(fun handle ->
      Vision_artifact_reference.is_referenced ~consumer_paths ~handle
      |> Result.map_error Vision_artifact_reference.error_to_string)
    ~dir
;;
