/**
 * @generated SignedSource<<52ee26815c0ca01531f2f12eae70a72c>>
 * @relayHash 3135192b0226ab8afc07c868685a7f6a
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 0a9b7d04460994c9f6acc12352759a3b503c10ac00d3129218ef39d511070c45

import { ConcreteRequest } from 'relay-runtime';
export type BoardTabHearthsQuery$variables = Record<PropertyKey, never>;
export type BoardTabHearthsQuery$data = {
  readonly boardHearths: ReadonlyArray<{
    readonly count: number;
    readonly name: string;
  }>;
};
export type BoardTabHearthsQuery = {
  response: BoardTabHearthsQuery$data;
  variables: BoardTabHearthsQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "alias": null,
    "args": null,
    "concreteType": "BoardHearth",
    "kind": "LinkedField",
    "name": "boardHearths",
    "plural": true,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "name",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "count",
        "storageKey": null
      }
    ],
    "storageKey": null
  }
];
return {
  "fragment": {
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "BoardTabHearthsQuery",
    "selections": (v0/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "BoardTabHearthsQuery",
    "selections": (v0/*:: as any*/)
  },
  "params": {
    "id": "0a9b7d04460994c9f6acc12352759a3b503c10ac00d3129218ef39d511070c45",
    "metadata": {},
    "name": "BoardTabHearthsQuery",
    "operationKind": "query",
    "text": null
  }
};
})();

(node as any).hash = "0ade21bf2e7cbfeb8c23508bf0504950";

export default node;
