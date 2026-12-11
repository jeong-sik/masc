/**
 * @generated SignedSource<<c35daeb920a00b1c7e518ca4a2995cfd>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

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
    "cacheID": "030b404bbe428dfec8aa13b8ea248559",
    "id": null,
    "metadata": {},
    "name": "KeeperAddonSubscriptionsQuery",
    "operationKind": "query",
    "text": "query KeeperAddonSubscriptionsQuery {\n  keeperAddonSubscriptions {\n    keeperName\n    installationId\n    runId\n    outputId\n    wake\n  }\n}\n"
  }
};
})();

(node as any).hash = "98dc590747e2b4a0c7a6f4b18d3cd7bc";

export default node;
