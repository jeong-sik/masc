/**
 * @generated SignedSource<<cb2691992c53d98f2f470aefcf5e0168>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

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
    "id": null,
    "metadata": {},
    "name": "PatchbayRelayCancelCheckRunMutation",
    "operationKind": "mutation",
    "text": "mutation PatchbayRelayCancelCheckRunMutation(\n  $runId: String!\n) {\n  cancelCheckRun(runId: $runId)\n}\n"
  }
};
})();

(node as any).hash = "d24e3ca26ca57600a705e3708968dd01";

export default node;
