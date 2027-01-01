// The Kotlin of a list to choose from. It goes with the screens that have one,
// and takes the menu that opens from Material.

export const listsFor = (pack: string): string => `package ${pack}

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription

/** A list that opens where somebody touches it. [shown] is how it looks while it is closed, with what is [chosen]. */
@Composable
fun Choice(
  chosen: String,
  offers: List<String>,
  onChange: (String) -> Unit,
  modifier: Modifier = Modifier,
  name: String = "",
  enabled: Boolean = true,
  shown: @Composable BoxScope.() -> Unit,
) {
  var isOpen by remember { mutableStateOf(false) }
  Box(
    modifier
      .clickable(enabled, role = Role.DropdownList) { isOpen = true }
      .then(if (name.isEmpty()) Modifier else Modifier.semantics { contentDescription = name; stateDescription = chosen }),
    propagateMinConstraints = true,
  ) {
    shown()
    DropdownMenu(isOpen, { isOpen = false }) {
      for (offer in offers) DropdownMenuItem({ Text(offer) }, { isOpen = false; onChange(offer) })
    }
  }
}
`
