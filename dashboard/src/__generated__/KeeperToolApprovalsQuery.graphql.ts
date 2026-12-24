/**
 * @generated SignedSource<<1e4613ede4a967a3df0088414c79a308>>
 * @relayHash 959087e569809fa4bb41de605368132d
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 69d8c01c465539fce77b53d9469c4d303813e406f2f9578bcc786cecf2ad1112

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
    readonly viewerCanAnswer: boolean;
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
},
v10 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "viewerCanAnswer",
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
          (v9/*:: as any*/),
          (v10/*:: as any*/)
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
          (v10/*:: as any*/),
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
    "cacheID": "959087e569809fa4bb41de605368132d",
    "id": "69d8c01c465539fce77b53d9469c4d303813e406f2f9578bcc786cecf2ad1112",
    "metadata": {},
    "name": "KeeperToolApprovalsQuery",
    "operationKind": "query",
    "text": "query KeeperToolApprovalsQuery {\n  keeperToolApprovals {\n    approvalId\n    toolCallId\n    keeperName\n    tool\n    args\n    question\n    because\n    askedAt\n    timeoutSec\n    pushedToOperator\n    viewerCanAnswer\n    id\n  }\n}\n"
  }
};
})();

(node as any).hash = "d0e5585e1266d0e1e985363085429c17";

export default node;
