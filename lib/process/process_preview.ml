let create () =
  Exec_buffer.create
    ~head_cap:Common.max_process_capture_head_bytes
    ~tail_cap:Common.max_process_capture_tail_bytes
;;

let chunk_size = 4096

type t = Untruncated_stdout of string | Truncated_stdout of string

let of_buffer buf =
  let text = Exec_buffer.render buf in
  if Exec_buffer.bytes_dropped buf = 0 then Untruncated_stdout text
  else Truncated_stdout text
;;

let text = function
  | Untruncated_stdout value | Truncated_stdout value -> value
;;
