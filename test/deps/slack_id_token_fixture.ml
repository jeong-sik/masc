(* See the interface. *)

(* One key for the run: 2048-bit generation is slow. *)
let key =
  lazy
    (Mirage_crypto_rng_unix.use_default ();
     Jose.Jwk.make_priv_rsa ~use:`Sig (Mirage_crypto_pk.Rsa.generate ~bits:2048 ()))
;;

let jwks () =
  Yojson.Safe.to_string
    (`Assoc [ "keys", `List [ Jose.Jwk.to_pub_json (Jose.Jwk.pub_of_priv (Lazy.force key)) ] ])
;;

let sign claims =
  let key = Lazy.force key in
  match
    Jose.Jws.sign
      ~header:(Jose.Header.make_header ~typ:"JWT" key)
      ~payload:(Yojson.Safe.to_string (`Assoc claims))
      key
  with
  | Ok jws -> Jose.Jws.to_string jws
  | Error (`Msg message) -> Alcotest.fail message
;;
