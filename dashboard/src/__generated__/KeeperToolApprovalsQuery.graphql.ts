/**
 * @generated SignedSource<<fd354b767e89fcbf487f2e8e05010b8f>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ConcreteRequest } from 'relay-runtime';
export type KeeperToolApprovalsQuery$variables = Record<PropertyKey, never>;
export type KeeperToolApprovalsQuery$data = {
  readonly keeperToolApprovals: ReadonlyArray<{
    readonly approvalId: string;
    readonly args: string;
    readonly askedAt: number;
    readonly because: string;
    readonly keeper: string;
    readonly question: string;
    readonly timeoutSec: number;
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
  "name": "keeper",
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
          (v8/*:: as any*/)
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
    "cacheID": "1af79ba2ca8150b07b929b88fe094a25",
    "id": null,
    "metadata": {},
    "name": "KeeperToolApprovalsQuery",
    "operationKind": "query",
    "text": "query KeeperToolApprovalsQuery {\n  keeperToolApprovals {\n    approvalId\n    toolCallId\n    keeper\n    tool\n    args\n    question\n    because\n    askedAt\n    timeoutSec\n    id\n  }\n}\n"
  }
};
})();

(node as any).hash = "384497b5a25fd2ccd512630d2443e0b2";

export default node;
