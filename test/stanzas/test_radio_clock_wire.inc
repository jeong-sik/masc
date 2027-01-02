; The JSON line masc-radio-decide reads and answers (lib/radio_clock_wire),
; over states written by hand and both interfaces of the executable. The
; worker checks both greetings and replies in test_radio_clock_decider.py.

(test
 (name test_radio_clock_wire)
 (modules test_radio_clock_wire radio_clock_log_cases)
 (deps ../bin/masc_radio_decide.exe)
 (libraries alcotest unix yojson masc.radio_clock_wire masc.radio_clock_laws masc.radio_clock_report masc.radio_source))
