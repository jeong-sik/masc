/**
 * @generated SignedSource<<343fc9111f4ead23b01d1c744aba53d7>>
 * @relayHash 0510eb6edf5b620566c39721b5cbf758
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID d2f5ebca6fd775937d8d3efe54a13463efb38676007b1e38eae243bd36b9e58c

import { ConcreteRequest } from 'relay-runtime';
export type LaneAddonActionState = "CONFIRMED" | "FAILED_BEFORE_EFFECT" | "OUTCOME_UNKNOWN" | "QUEUED" | "RUNNING" | "%future added value";
export type LaneAddonActionStatusRelayQuery$variables = {
  instanceId: string;
  requestId: string;
};
export type LaneAddonActionStatusRelayQuery$data = {
  readonly laneAddonActionStatus: {
    readonly __typename: "LaneAddonActionReceipt";
    readonly actionJson: string;
    readonly detail: string | null | undefined;
    readonly incarnation: string;
    readonly instanceId: string;
    readonly requestId: string;
    readonly resultJson: string | null | undefined;
    readonly state: LaneAddonActionState;
  } | {
    readonly __typename: "LaneAddonActionStatusUnavailable";
    readonly unavailableDetail: string;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type LaneAddonActionStatusRelayQuery = {
  response: LaneAddonActionStatusRelayQuery$data;
  variables: LaneAddonActionStatusRelayQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "instanceId"
  },
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "requestId"
  }
],
v1 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "instanceId",
        "variableName": "instanceId"
      },
      {
        "kind": "Variable",
        "name": "requestId",
        "variableName": "requestId"
      }
    ],
    "concreteType": null,
    "kind": "LinkedField",
    "name": "laneAddonActionStatus",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "__typename",
        "storageKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "instanceId",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "incarnation",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "requestId",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "state",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "actionJson",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "resultJson",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "detail",
            "storageKey": null
          }
        ],
        "type": "LaneAddonActionReceipt",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": [
          {
            "alias": "unavailableDetail",
            "args": null,
            "kind": "ScalarField",
            "name": "detail",
            "storageKey": null
          }
        ],
        "type": "LaneAddonActionStatusUnavailable",
        "abstractKey": null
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
    "name": "LaneAddonActionStatusRelayQuery",
    "selections": (v1/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "LaneAddonActionStatusRelayQuery",
    "selections": (v1/*:: as any*/)
  },
  "params": {
    "cacheID": "0510eb6edf5b620566c39721b5cbf758",
    "id": "d2f5ebca6fd775937d8d3efe54a13463efb38676007b1e38eae243bd36b9e58c",
    "metadata": {},
    "name": "LaneAddonActionStatusRelayQuery",
    "operationKind": "query",
    "text": "query LaneAddonActionStatusRelayQuery(\n  $instanceId: String!\n  $requestId: String!\n) {\n  laneAddonActionStatus(instanceId: $instanceId, requestId: $requestId) {\n    __typename\n    ... on LaneAddonActionReceipt {\n      instanceId\n      incarnation\n      requestId\n      state\n      actionJson\n      resultJson\n      detail\n    }\n    ... on LaneAddonActionStatusUnavailable {\n      unavailableDetail: detail\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "596a69ebe41f7106090b113189c98822";

export default node;
