let is_chacha20 cipher =
  Tls.Ciphersuite.ciphersuite_privprot cipher = `AEAD Tls.Ciphersuite.CHACHA20_POLY1305
;;

let preferred =
  let chacha20, others = List.partition is_chacha20 Tls.Config.Ciphers.default in
  chacha20 @ others
;;
