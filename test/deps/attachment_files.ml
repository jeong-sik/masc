let path store parts =
  List.fold_left Filename.concat (Attachment_store.root_dir store) parts
;;

let names directory =
  if Sys.file_exists directory then Array.to_list (Sys.readdir directory) else []
;;

let digests = List.filter_map (fun name -> Result.to_option (Agent_core_sha256.of_hex name))

let blobs store =
  let root = path store [ "blobs" ] in
  names root |> List.concat_map (fun shard -> digests (names (Filename.concat root shard)))
;;

let pins store ~keeper = digests (names (path store [ "ephemeral"; keeper ]))

let remove store ~sha256 =
  let digest = Agent_core_sha256.to_hex sha256 in
  let shard = String.sub digest 0 2 in
  Sys.remove (path store [ "blobs"; shard; digest ]);
  Sys.remove (path store [ "meta"; shard; digest ^ ".json" ])
;;
