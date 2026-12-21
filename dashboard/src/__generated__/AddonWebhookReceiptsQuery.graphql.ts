/**
 * @generated SignedSource<<5c14daf59736695b4e8ce41565fab672>>
 * @relayHash d1ff0e8695ffbc4fdfdec53cefff9e9c
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID b9c63b0bd391c5f256c5efbdb96303a221608bec32b7b5212db1dbeb34257419

import { ConcreteRequest } from 'relay-runtime';
export type AddonWebhookReceiptsQuery$variables = {
  installationId: string;
  runId: string;
};
export type AddonWebhookReceiptsQuery$data = {
  readonly laneAddonWebhookReceipts: ReadonlyArray<{
    readonly direction: string;
    readonly httpStatus: number | null | undefined;
    readonly observedAt: number;
    readonly status: string;
  }> | null | undefined;
};
export type AddonWebhookReceiptsQuery = {
  response: AddonWebhookReceiptsQuery$data;
  variables: AddonWebhookReceiptsQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "installationId"
  },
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
        "name": "installationId",
        "variableName": "installationId"
      },
      {
        "kind": "Variable",
        "name": "runId",
        "variableName": "runId"
      }
    ],
    "concreteType": "LaneAddonWebhookReceipt",
    "kind": "LinkedField",
    "name": "laneAddonWebhookReceipts",
    "plural": true,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "observedAt",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "direction",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "status",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "httpStatus",
        "storageKey": null
      }
    ],
    "storageKey": null
  }
];
return {
  "fragment": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Fragment",
    "metadata": null,
    "name": "AddonWebhookReceiptsQuery",
    "selections": (v1/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "AddonWebhookReceiptsQuery",
    "selections": (v1/*:: as any*/)
  },
  "params": {
    "cacheID": "d1ff0e8695ffbc4fdfdec53cefff9e9c",
    "id": "b9c63b0bd391c5f256c5efbdb96303a221608bec32b7b5212db1dbeb34257419",
    "metadata": {},
    "name": "AddonWebhookReceiptsQuery",
    "operationKind": "query",
    "text": "query AddonWebhookReceiptsQuery(\n  $installationId: String!\n  $runId: String!\n) {\n  laneAddonWebhookReceipts(installationId: $installationId, runId: $runId) {\n    observedAt\n    direction\n    status\n    httpStatus\n  }\n}\n"
  }
};
})();

(node as any).hash = "a8e6bd37b8c1a461eda8736685221e72";

export default node;
