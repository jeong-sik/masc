/**
 * @generated SignedSource<<990d089b0be7ac7788c3445042190f07>>
 * @relayHash 412e4f07eb7c3ac43d67226539ebe366
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 4478f362388b4b3d895b43f23b84467d251f6a47c1ced29cf96de033db81dc21

import { ConcreteRequest } from 'relay-runtime';
export type EfficiencyTabKeeperEfficiencyQuery$variables = Record<PropertyKey, never>;
export type EfficiencyTabKeeperEfficiencyQuery$data = {
  readonly keeperEfficiency: {
    readonly keepers: ReadonlyArray<{
      readonly cacheHitPct: number | null | undefined;
      readonly keeper: string;
      readonly turns: number;
    }>;
  };
};
export type EfficiencyTabKeeperEfficiencyQuery = {
  response: EfficiencyTabKeeperEfficiencyQuery$data;
  variables: EfficiencyTabKeeperEfficiencyQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "alias": null,
    "args": null,
    "concreteType": "KeeperEfficiencyMonth",
    "kind": "LinkedField",
    "name": "keeperEfficiency",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "concreteType": "KeeperEfficiencyRow",
        "kind": "LinkedField",
        "name": "keepers",
        "plural": true,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "keeper",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "turns",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "cacheHitPct",
            "storageKey": null
          }
        ],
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
    "name": "EfficiencyTabKeeperEfficiencyQuery",
    "selections": (v0/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "EfficiencyTabKeeperEfficiencyQuery",
    "selections": (v0/*:: as any*/)
  },
  "params": {
    "cacheID": "412e4f07eb7c3ac43d67226539ebe366",
    "id": "4478f362388b4b3d895b43f23b84467d251f6a47c1ced29cf96de033db81dc21",
    "metadata": {},
    "name": "EfficiencyTabKeeperEfficiencyQuery",
    "operationKind": "query",
    "text": "query EfficiencyTabKeeperEfficiencyQuery {\n  keeperEfficiency {\n    keepers {\n      keeper\n      turns\n      cacheHitPct\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "48003ea2779f8221371ab797a0132e94";

export default node;
