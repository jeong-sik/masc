module Reading = Radio_voices.Reading

let ok = function Ok v -> v | Error why -> Alcotest.fail why

(* An empty MPEG 1 Layer III frame, 128 kbit/s at 44.1 kHz. *)
let frame =
  let header = "\xff\xfb\x90\x00" and bytes = 144 * 128_000 / 44_100 in
  header ^ String.make (bytes - String.length header) '\000'

let line = frame ^ frame

type service = {
  calls : int ref;
  replace_key : string -> unit;
  number : string ref;
  answer : (unit -> (string, string) result) ref;
}

let initial_key = "offline"

let with_studio act =
  Eio_main.run (fun env ->
      ok (Radio_voices.Master.in_a_folder (fun folder ->
          let supplied = Filename.concat folder "fixture" in
          Out_channel.with_open_gen [ Open_creat; Open_excl; Open_wronly ] 0o600 supplied
            (fun out -> output_string out initial_key);
          let service = {
            replace_key = (fun key -> Out_channel.with_open_bin supplied (fun out -> output_string out key));
            calls = ref 0; number = ref "firstVoiceId"; answer = ref (fun () -> Ok line)
          } in
          let connect ~url:_ ~closed:_ talk =
            incr service.calls;
            Result.bind (!(service.answer) ()) (fun bytes ->
                let final = Yojson.Safe.to_string
                    (`Assoc [ "audio", `String (Base64.encode_string bytes); "is_final", `Bool true ]) in
                let hear () = Some final in
                talk { Radio_voices.Dialogue.send = ignore; hear }) in
          let studio = Reading.create env {
            folder; numbers = (fun () -> Ok [ "rin", !(service.number) ]);
            eleven = { address = ""; model = ""; key_file = Some supplied; connect; dialogue_address = "" };
            masc = None; preset = None; local_directory = None; say = None; ffmpeg = None } in
          act ~folder service studio;
          Ok ())))
