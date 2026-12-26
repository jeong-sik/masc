type t =
  { text : Cstruct.t
  ; taken : int
  }

let text line = line.text
let consume reader line = Eio.Buf_read.consume reader line.taken

(* The first [scanned] bytes hold no line feed. A read moves the buffered bytes
   when it makes room, the read that finds the end of the input too, so they
   are asked for again after each one. *)
let rec find reader ~scanned =
  let buffered = Eio.Buf_read.peek reader in
  let { Cstruct.buffer; off; len } = buffered in
  match Bigstringaf.memchr buffer (off + scanned) '\n' (len - scanned) with
  | -1 ->
    (match Eio.Buf_read.ensure reader (len + 1) with
     | () -> find reader ~scanned:len
     | exception End_of_file when len > 0 ->
       { text = Eio.Buf_read.peek reader; taken = len })
  | found ->
    let ending = found - off in
    let length =
      if ending > 0 && Char.equal (Cstruct.get_char buffered (ending - 1)) '\r'
      then ending - 1
      else ending
    in
    { text = Cstruct.sub buffered 0 length; taken = ending + 1 }
;;

let next reader = find reader ~scanned:0

let line reader =
  let line = next reader in
  let text = Cstruct.to_string line.text in
  consume reader line;
  text
;;
