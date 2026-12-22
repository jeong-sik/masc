/**
 * @generated SignedSource<<c51638086d3ba6b6b63f061e6441d1c9>>
 * @relayHash c6fa2ba56691dccffdf54424168f5a16
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 5f673fda4390b198bd34532f2576f0e7f46b3e51a14390e3813c8b65f1593f61

import { ConcreteRequest } from 'relay-runtime';
export type dashboardRuntimeParamsQuery$variables = Record<PropertyKey, never>;
export type dashboardRuntimeParamsQuery$data = {
  readonly runtimeParams: ReadonlyArray<{
    readonly current: {
      readonly __typename: "RuntimeParamBoolValue";
      readonly boolValue: boolean;
    } | {
      readonly __typename: "RuntimeParamFloatValue";
      readonly floatValue: number;
    } | {
      readonly __typename: "RuntimeParamIntValue";
      readonly intValue: number;
    } | {
      readonly __typename: "RuntimeParamStructuredValue";
      readonly json: string;
    } | {
      readonly __typename: "RuntimeParamTextValue";
      readonly textValue: string;
    } | {
      // This will never be '%other', but we need some
      // value in case none of the concrete values match.
      readonly __typename: "%other";
    } | null | undefined;
    readonly default: {
      readonly __typename: "RuntimeParamBoolValue";
      readonly boolValue: boolean;
    } | {
      readonly __typename: "RuntimeParamFloatValue";
      readonly floatValue: number;
    } | {
      readonly __typename: "RuntimeParamIntValue";
      readonly intValue: number;
    } | {
      readonly __typename: "RuntimeParamStructuredValue";
      readonly json: string;
    } | {
      readonly __typename: "RuntimeParamTextValue";
      readonly textValue: string;
    } | {
      // This will never be '%other', but we need some
      // value in case none of the concrete values match.
      readonly __typename: "%other";
    } | null | undefined;
    readonly hasOverride: boolean;
    readonly key: string;
    readonly meta: {
      readonly choices: ReadonlyArray<string>;
      readonly description: string;
      readonly maxValue: {
        readonly __typename: "RuntimeParamBoolValue";
        readonly boolValue: boolean;
      } | {
        readonly __typename: "RuntimeParamFloatValue";
        readonly floatValue: number;
      } | {
        readonly __typename: "RuntimeParamIntValue";
        readonly intValue: number;
      } | {
        readonly __typename: "RuntimeParamStructuredValue";
        readonly json: string;
      } | {
        readonly __typename: "RuntimeParamTextValue";
        readonly textValue: string;
      } | {
        // This will never be '%other', but we need some
        // value in case none of the concrete values match.
        readonly __typename: "%other";
      } | null | undefined;
      readonly minValue: {
        readonly __typename: "RuntimeParamBoolValue";
        readonly boolValue: boolean;
      } | {
        readonly __typename: "RuntimeParamFloatValue";
        readonly floatValue: number;
      } | {
        readonly __typename: "RuntimeParamIntValue";
        readonly intValue: number;
      } | {
        readonly __typename: "RuntimeParamStructuredValue";
        readonly json: string;
      } | {
        readonly __typename: "RuntimeParamTextValue";
        readonly textValue: string;
      } | {
        // This will never be '%other', but we need some
        // value in case none of the concrete values match.
        readonly __typename: "%other";
      } | null | undefined;
      readonly valueType: string;
    } | null | undefined;
  }>;
};
export type dashboardRuntimeParamsQuery = {
  response: dashboardRuntimeParamsQuery$data;
  variables: dashboardRuntimeParamsQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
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
        "name": "boolValue",
        "storageKey": null
      }
    ],
    "type": "RuntimeParamBoolValue",
    "abstractKey": null
  },
  {
    "kind": "InlineFragment",
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "floatValue",
        "storageKey": null
      }
    ],
    "type": "RuntimeParamFloatValue",
    "abstractKey": null
  },
  {
    "kind": "InlineFragment",
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "intValue",
        "storageKey": null
      }
    ],
    "type": "RuntimeParamIntValue",
    "abstractKey": null
  },
  {
    "kind": "InlineFragment",
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "textValue",
        "storageKey": null
      }
    ],
    "type": "RuntimeParamTextValue",
    "abstractKey": null
  },
  {
    "kind": "InlineFragment",
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "json",
        "storageKey": null
      }
    ],
    "type": "RuntimeParamStructuredValue",
    "abstractKey": null
  }
],
v1 = [
  {
    "alias": null,
    "args": null,
    "concreteType": "RuntimeParam",
    "kind": "LinkedField",
    "name": "runtimeParams",
    "plural": true,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "key",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": null,
        "kind": "LinkedField",
        "name": "current",
        "plural": false,
        "selections": (v0/*:: as any*/),
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": null,
        "kind": "LinkedField",
        "name": "default",
        "plural": false,
        "selections": (v0/*:: as any*/),
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "hasOverride",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "RuntimeParamMeta",
        "kind": "LinkedField",
        "name": "meta",
        "plural": false,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "description",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "valueType",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": null,
            "kind": "LinkedField",
            "name": "minValue",
            "plural": false,
            "selections": (v0/*:: as any*/),
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": null,
            "kind": "LinkedField",
            "name": "maxValue",
            "plural": false,
            "selections": (v0/*:: as any*/),
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "choices",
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
    "name": "dashboardRuntimeParamsQuery",
    "selections": (v1/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "dashboardRuntimeParamsQuery",
    "selections": (v1/*:: as any*/)
  },
  "params": {
    "cacheID": "c6fa2ba56691dccffdf54424168f5a16",
    "id": "5f673fda4390b198bd34532f2576f0e7f46b3e51a14390e3813c8b65f1593f61",
    "metadata": {},
    "name": "dashboardRuntimeParamsQuery",
    "operationKind": "query",
    "text": "query dashboardRuntimeParamsQuery {\n  runtimeParams {\n    key\n    current {\n      __typename\n      ... on RuntimeParamBoolValue {\n        boolValue\n      }\n      ... on RuntimeParamFloatValue {\n        floatValue\n      }\n      ... on RuntimeParamIntValue {\n        intValue\n      }\n      ... on RuntimeParamTextValue {\n        textValue\n      }\n      ... on RuntimeParamStructuredValue {\n        json\n      }\n    }\n    default {\n      __typename\n      ... on RuntimeParamBoolValue {\n        boolValue\n      }\n      ... on RuntimeParamFloatValue {\n        floatValue\n      }\n      ... on RuntimeParamIntValue {\n        intValue\n      }\n      ... on RuntimeParamTextValue {\n        textValue\n      }\n      ... on RuntimeParamStructuredValue {\n        json\n      }\n    }\n    hasOverride\n    meta {\n      description\n      valueType\n      minValue {\n        __typename\n        ... on RuntimeParamBoolValue {\n          boolValue\n        }\n        ... on RuntimeParamFloatValue {\n          floatValue\n        }\n        ... on RuntimeParamIntValue {\n          intValue\n        }\n        ... on RuntimeParamTextValue {\n          textValue\n        }\n        ... on RuntimeParamStructuredValue {\n          json\n        }\n      }\n      maxValue {\n        __typename\n        ... on RuntimeParamBoolValue {\n          boolValue\n        }\n        ... on RuntimeParamFloatValue {\n          floatValue\n        }\n        ... on RuntimeParamIntValue {\n          intValue\n        }\n        ... on RuntimeParamTextValue {\n          textValue\n        }\n        ... on RuntimeParamStructuredValue {\n          json\n        }\n      }\n      choices\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "9ce6b150a521eace4f7323ad5e63dad9";

export default node;
