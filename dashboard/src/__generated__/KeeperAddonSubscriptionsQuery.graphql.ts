/**
 * @generated SignedSource<<8c9e5696f58c1dc9eb939c0468e4b528>>
 * @relayHash 030b404bbe428dfec8aa13b8ea248559
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 8b8a03a1c35f8a8bdd30209d1b4278cfbe27ce0b8662a7a803e703ce7c36791a

import { ConcreteRequest } from 'relay-runtime';
export type KeeperAddonSubscriptionsQuery$variables = Record<PropertyKey, never>;
export type KeeperAddonSubscriptionsQuery$data = {
  readonly keeperAddonSubscriptions: ReadonlyArray<{
    readonly installationId: string;
    readonly keeperName: string;
    readonly outputId: string;
    readonly runId: string;
    readonly wake: boolean;
  }>;
};
export type KeeperAddonSubscriptionsQuery = {
  response: KeeperAddonSubscriptionsQuery$data;
  variables: KeeperAddonSubscriptionsQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "alias": null,
    "args": null,
    "concreteType": "KeeperAddonSubscription",
    "kind": "LinkedField",
    "name": "keeperAddonSubscriptions",
    "plural": true,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "keeperName",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "installationId",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "runId",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "outputId",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "wake",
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
    "name": "KeeperAddonSubscriptionsQuery",
    "selections": (v0/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "KeeperAddonSubscriptionsQuery",
    "selections": (v0/*:: as any*/)
  },
  "params": {
    "id": "8b8a03a1c35f8a8bdd30209d1b4278cfbe27ce0b8662a7a803e703ce7c36791a",
    "metadata": {},
    "name": "KeeperAddonSubscriptionsQuery",
    "operationKind": "query",
    "text": null
  }
};
})();

(node as any).hash = "98dc590747e2b4a0c7a6f4b18d3cd7bc";

export default node;
