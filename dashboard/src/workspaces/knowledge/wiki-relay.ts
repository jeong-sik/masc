import { graphql } from 'relay-runtime'

export const wikiTabSaveMutation = graphql`
  mutation WikiTabSaveMutation($input: SaveWikiPageInput!) {
    saveWikiPage(input: $input) {
      __typename
      ... on SaveWikiPageSuccess {
        action
        slug
        revision
        sha256
        warnings
        missingMediaRefs
        savedPage: page {
          ...WikiPageDetail_page
          ...WikiPageDetail_inline
        }
      }
      ... on SaveWikiPageConflict {
        message
        currentPage: page {
          ...WikiPageDetail_page
          ...WikiPageDetail_inline
        }
      }
      ... on SaveWikiPageValidationFailure {
        field
        message
      }
      ... on SaveWikiPageUnavailable {
        message
      }
    }
  }
`
