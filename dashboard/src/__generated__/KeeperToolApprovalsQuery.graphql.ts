/**
 * @generated SignedSource<<924c89c74f42af9dc2b14216134ccf53>>
 * @relayHash c7222fee9980195d90cf048cdda343b4
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 13378d5136859e09ce4ea590f45ac52219d66ad3302a15f2151222944cfef031

import { ConcreteRequest } from 'relay-runtime';
export type KeeperToolApprovalsQuery$variables = Record<PropertyKey, never>;
export type KeeperToolApprovalsQuery$data = {
  readonly keeperToolApprovals: ReadonlyArray<{
    readonly approvalId: string;
    readonly args: string;
    readonly askedAt: number;
    readonly because: string;
    readonly keeperName: string;
    readonly pushedToOperator: boolean | null | undefined;
    readonly question: string;
    readonly timeoutSec: number | null | undefined;
    readonly tool: string;
    readonly toolCallId: string;
  }>;
};
export type KeeperToolApprovalsQuery = {
  response: KeeperToolApprovalsQuery$data;
  variables: KeeperToolApprovalsQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "approvalId",
  "storageKey": null
},
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "toolCallId",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "keeperName",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "tool",
  "storageKey": null
},
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "args",
  "storageKey": null
},
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "question",
  "storageKey": null
},
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "because",
  "storageKey": null
},
v7 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "askedAt",
  "storageKey": null
},
v8 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "timeoutSec",
  "storageKey": null
},
v9 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "pushedToOperator",
  "storageKey": null
};
return {
  "fragment": {
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "KeeperToolApprovalsQuery",
    "selections": [
      {
        "alias": null,
        "args": null,
        "concreteType": "KeeperToolApproval",
        "kind": "LinkedField",
        "name": "keeperToolApprovals",
        "plural": true,
        "selections": [
          (v0/*:: as any*/),
          (v1/*:: as any*/),
          (v2/*:: as any*/),
          (v3/*:: as any*/),
          (v4/*:: as any*/),
          (v5/*:: as any*/),
          (v6/*:: as any*/),
          (v7/*:: as any*/),
          (v8/*:: as any*/),
          (v9/*:: as any*/)
        ],
        "storageKey": null
      }
    ],
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "KeeperToolApprovalsQuery",
    "selections": [
      {
        "alias": null,
        "args": null,
        "concreteType": "KeeperToolApproval",
        "kind": "LinkedField",
        "name": "keeperToolApprovals",
        "plural": true,
        "selections": [
          (v0/*:: as any*/),
          (v1/*:: as any*/),
          (v2/*:: as any*/),
          (v3/*:: as any*/),
          (v4/*:: as any*/),
          (v5/*:: as any*/),
          (v6/*:: as any*/),
          (v7/*:: as any*/),
          (v8/*:: as any*/),
          (v9/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "id",
            "storageKey": null
          }
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "c7222fee9980195d90cf048cdda343b4",
    "id": "13378d5136859e09ce4ea590f45ac52219d66ad3302a15f2151222944cfef031",
    "metadata": {},
    "name": "KeeperToolApprovalsQuery",
    "operationKind": "query",
    "text": "query KeeperToolApprovalsQuery {\n  keeperToolApprovals {\n    approvalId\n    toolCallId\n    keeperName\n    tool\n    args\n    question\n    because\n    askedAt\n    timeoutSec\n    pushedToOperator\n    id\n  }\n}\n"
  }
};
})();

(node as any).hash = "0decdfb7ef9c0f88ac769bbc00c80356";

export default node;
