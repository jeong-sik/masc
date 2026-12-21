/**
 * @generated SignedSource<<cebfa2bdf2a0a9750a8f0a220ef5c034>>
 * @relayHash 1b841b444cd4e7f6cb9e8e32af92ebca
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 7417f18b914a15879a79f5a559e21ea7804eba5d40ff665d2d79b14643f8a62d

import { ConcreteRequest } from 'relay-runtime';
export type KeeperToolApprovalsQuery$variables = Record<PropertyKey, never>;
export type KeeperToolApprovalsQuery$data = {
  readonly keeperToolApprovals: ReadonlyArray<{
    readonly approvalId: string;
    readonly args: string;
    readonly askedAt: number;
    readonly because: string;
    readonly keeper: string;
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
    "cacheID": "1b841b444cd4e7f6cb9e8e32af92ebca",
    "id": "7417f18b914a15879a79f5a559e21ea7804eba5d40ff665d2d79b14643f8a62d",
    "metadata": {},
    "name": "KeeperToolApprovalsQuery",
    "operationKind": "query",
    "text": "query KeeperToolApprovalsQuery {\n  keeperToolApprovals {\n    approvalId\n    toolCallId\n    keeper\n    tool\n    args\n    question\n    because\n    askedAt\n    timeoutSec\n    pushedToOperator\n    id\n  }\n}\n"
  }
};
})();

(node as any).hash = "71b9591055cf59447dc1db48abfe27e6";

export default node;
