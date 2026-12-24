(test
 (name test_dashboard_link)
 (modules test_dashboard_link)
 (deps fixtures/dashboard-links.json)
 (libraries masc.dashboard_link yojson alcotest))
