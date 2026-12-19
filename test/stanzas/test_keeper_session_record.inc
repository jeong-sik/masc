; The writers a Keeper session has read: kept until a clear leaves the
; session without a message, and unrecorded when a line does not decode.

(test
 (name test_keeper_session_record)
 (modules test_keeper_session_record)
 (libraries masc_test_deps masc.auth masc.outside_text_laws unix))
