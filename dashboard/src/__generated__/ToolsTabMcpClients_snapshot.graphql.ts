/**
 * @generated SignedSource<<3a2386b3b95a60e41ba299d03c9d60e8>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type ToolsTabMcpClients_snapshot$data = {
  readonly clients: ReadonlyArray<{
    readonly id: string;
    readonly name: string;
    readonly " $fragmentSpreads": FragmentRefs<"ToolsTabMcpClientRow_client">;
  }>;
  readonly generatedAt: string;
  readonly readFailures: ReadonlyArray<string>;
  readonly " $fragmentType": "ToolsTabMcpClients_snapshot";
};
export type ToolsTabMcpClients_snapshot$key = {
  readonly " $data"?: ToolsTabMcpClients_snapshot$data;
  readonly " $fragmentSpreads": FragmentRefs<"ToolsTabMcpClients_snapshot">;
};

const node: ReaderFragment = {
  "argumentDefinitions": [],
  "kind": "Fragment",
  "metadata": null,
  "name": "ToolsTabMcpClients_snapshot",
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "generatedAt",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "readFailures",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "concreteType": "McpClient",
      "kind": "LinkedField",
      "name": "clients",
      "plural": true,
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "id",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "name",
          "storageKey": null
        },
        {
          "args": null,
          "kind": "FragmentSpread",
          "name": "ToolsTabMcpClientRow_client"
        }
      ],
      "storageKey": null
    }
  ],
  "type": "McpClientsSnapshot",
  "abstractKey": null
};

(node as any).hash = "f35e0c405f1873a86c7fe9b63ef714a6";

export default node;
