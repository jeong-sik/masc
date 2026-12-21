/**
 * @generated SignedSource<<0a8a2cc748a091bffb44c53fc5f86383>>
 * @relayHash d7c2562b4adb323076803e534da359fb
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID d23466f8b929e08ba2186e0eb8dc54278db3f0e421f43b17935a497b733055d8

import { ConcreteRequest } from 'relay-runtime';
export type CheckRunCancel = "ALREADY_ENDED" | "STOP_REQUESTED" | "UNKNOWN_RUN" | "%future added value";
export type PatchbayRelayCancelCheckRunMutation$variables = {
  runId: string;
};
export type PatchbayRelayCancelCheckRunMutation$data = {
  readonly cancelCheckRun: CheckRunCancel;
};
export type PatchbayRelayCancelCheckRunMutation = {
  response: PatchbayRelayCancelCheckRunMutation$data;
  variables: PatchbayRelayCancelCheckRunMutation$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "runId"
  }
],
v1 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "runId",
        "variableName": "runId"
      }
    ],
    "kind": "ScalarField",
    "name": "cancelCheckRun",
    "storageKey": null
  }
];
return {
  "fragment": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Fragment",
    "metadata": null,
    "name": "PatchbayRelayCancelCheckRunMutation",
    "selections": (v1/*:: as any*/),
    "type": "Mutation",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "PatchbayRelayCancelCheckRunMutation",
    "selections": (v1/*:: as any*/)
  },
  "params": {
    "cacheID": "d7c2562b4adb323076803e534da359fb",
    "id": "d23466f8b929e08ba2186e0eb8dc54278db3f0e421f43b17935a497b733055d8",
    "metadata": {},
    "name": "PatchbayRelayCancelCheckRunMutation",
    "operationKind": "mutation",
    "text": "mutation PatchbayRelayCancelCheckRunMutation(\n  $runId: String!\n) {\n  cancelCheckRun(runId: $runId)\n}\n"
  }
};
})();

(node as any).hash = "d24e3ca26ca57600a705e3708968dd01";

export default node;
