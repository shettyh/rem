package com.shettyh.rem.features.decks

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Add
import androidx.compose.material.icons.outlined.ChevronRight
import androidx.compose.material.icons.outlined.CreateNewFolder
import androidx.compose.material.icons.outlined.DeleteOutline
import androidx.compose.material.icons.outlined.Download
import androidx.compose.material.icons.outlined.Edit
import androidx.compose.material.icons.outlined.ExpandLess
import androidx.compose.material.icons.outlined.ExpandMore
import androidx.compose.material.icons.outlined.Folder
import androidx.compose.material.icons.outlined.MoreVert
import androidx.compose.material.icons.outlined.PlayArrow
import androidx.compose.material.icons.outlined.Settings
import androidx.compose.material.icons.outlined.Style
import androidx.compose.material.icons.outlined.Tune
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.material3.adaptive.ExperimentalMaterial3AdaptiveApi
import androidx.compose.material3.adaptive.layout.AnimatedPane
import androidx.compose.material3.adaptive.layout.ListDetailPaneScaffold
import androidx.compose.material3.adaptive.layout.ListDetailPaneScaffoldRole
import androidx.compose.material3.adaptive.layout.PaneAdaptedValue
import androidx.compose.material3.adaptive.navigation.BackNavigationBehavior
import androidx.compose.material3.adaptive.navigation.rememberListDetailPaneScaffoldNavigator
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewmodel.compose.viewModel
import com.shettyh.rem.contracts.LocalRemAppServices
import com.shettyh.rem.contracts.RemAppServices
import com.shettyh.rem.ffi.CustomStudyModeModel
import com.shettyh.rem.ffi.DeckModel
import com.shettyh.rem.ui.components.RemConfirmDialog
import com.shettyh.rem.ui.components.RemDeckBadge
import com.shettyh.rem.ui.components.RemEmptyState
import com.shettyh.rem.ui.theme.RemLayout
import com.shettyh.rem.ui.theme.RemThemeTokens
import kotlinx.coroutines.launch

/**
 * Adaptive Decks screen using Material 3 [ListDetailPaneScaffold]:
 * - Expanded widths (tablets / unfolded foldables): hierarchical [DeckTreeNode] list and
 *   [DeckDetailPane] side-by-side.
 * - Compact widths: single-pane list -> detail transitions with predictive back.
 */
@OptIn(ExperimentalMaterial3AdaptiveApi::class, ExperimentalMaterial3Api::class)
@Composable
fun DecksScreen(
    onStartStudy: (deckId: String, customMode: CustomStudyModeModel?, customValue: UInt?) -> Unit,
    onAddCard: (deckId: String) -> Unit,
    onEditCard: (deckId: String, cardId: String) -> Unit,
    onImportApkg: () -> Unit,
    onOpenSettings: () -> Unit,
    modifier: Modifier = Modifier,
    initialOpenNewDeck: Boolean = false,
    services: RemAppServices = LocalRemAppServices.current,
    viewModel: DecksViewModel = viewModel(factory = DecksViewModel.factory(services)),
) {
    val uiState by viewModel.uiState.collectAsStateWithLifecycle()
    val colors = RemThemeTokens.colors
    val scope = rememberCoroutineScope()
    val navigator = rememberListDetailPaneScaffoldNavigator<String>()

    var showCreateSheet by rememberSaveable { mutableStateOf(initialOpenNewDeck) }
    var createParentPath by rememberSaveable { mutableStateOf<String?>(null) }
    var editingDeck by remember { mutableStateOf<DeckModel?>(null) }
    var optionsDeckId by rememberSaveable { mutableStateOf<String?>(null) }
    var customStudyTarget by remember { mutableStateOf<Pair<String, String>?>(null) }
    var nodePendingDelete by remember { mutableStateOf<DeckTreeNode?>(null) }

    val isDualPane =
        navigator.scaffoldValue[ListDetailPaneScaffoldRole.List] == PaneAdaptedValue.Expanded &&
            navigator.scaffoldValue[ListDetailPaneScaffoldRole.Detail] == PaneAdaptedValue.Expanded

    BackHandler(enabled = navigator.canNavigateBack(BackNavigationBehavior.PopUntilContentChange)) {
        navigator.navigateBack(BackNavigationBehavior.PopUntilContentChange)
    }

    fun openDeck(deckId: String) {
        viewModel.selectDeck(deckId)
        navigator.navigateTo(ListDetailPaneScaffoldRole.Detail, deckId)
    }

    val availableParentPaths = remember(uiState.summaries) {
        uiState.summaries
            .flatMap { listOf(it.name) + DeckTreeBuilder.ancestorPaths(it.name) }
            .distinct()
            .sortedBy { it.lowercase() }
    }

    ListDetailPaneScaffold(
        modifier = modifier
            .fillMaxSize()
            .testTag("decks.scaffold"),
        directive = navigator.scaffoldDirective,
        value = navigator.scaffoldValue,
        listPane = {
            AnimatedPane {
                Scaffold(
                    containerColor = colors.bg,
                    topBar = {
                        TopAppBar(
                            title = {
                                Text(
                                    text = "Decks",
                                    style = MaterialTheme.typography.headlineSmall,
                                    color = colors.text,
                                )
                            },
                            actions = {
                                IconButton(
                                    onClick = onImportApkg,
                                    modifier = Modifier.testTag("decks.importButton"),
                                ) {
                                    Icon(
                                        imageVector = Icons.Outlined.Download,
                                        contentDescription = "Import .apkg deck",
                                        tint = colors.muted,
                                    )
                                }
                                IconButton(
                                    onClick = {
                                        createParentPath = null
                                        editingDeck = null
                                        showCreateSheet = true
                                    },
                                    modifier = Modifier.testTag("decks.newDeckButton"),
                                ) {
                                    Icon(
                                        imageVector = Icons.Outlined.Add,
                                        contentDescription = "Create deck",
                                        tint = colors.accent,
                                    )
                                }
                                IconButton(
                                    onClick = onOpenSettings,
                                    modifier = Modifier.testTag("decks.settingsButton"),
                                ) {
                                    Icon(
                                        imageVector = Icons.Outlined.Settings,
                                        contentDescription = "Settings",
                                        tint = colors.muted,
                                    )
                                }
                            },
                            colors = TopAppBarDefaults.topAppBarColors(
                                containerColor = colors.bg,
                                scrolledContainerColor = colors.chrome,
                            ),
                        )
                    },
                ) { innerPadding ->
                    when {
                        uiState.isLoading && uiState.visibleNodes.isEmpty() -> {
                            Box(
                                modifier = Modifier
                                    .fillMaxSize()
                                    .padding(innerPadding),
                                contentAlignment = Alignment.Center,
                            ) {
                                CircularProgressIndicator(color = colors.accent)
                            }
                        }

                        uiState.visibleNodes.isEmpty() -> {
                            Box(
                                modifier = Modifier
                                    .fillMaxSize()
                                    .padding(innerPadding),
                                contentAlignment = Alignment.Center,
                            ) {
                                RemEmptyState(
                                    icon = Icons.Outlined.Style,
                                    title = "No decks yet",
                                    subtitle = "Create a deck to organize flashcards, or import an Anki .apkg archive.",
                                    primaryActionLabel = "Create Deck",
                                    onPrimaryAction = {
                                        createParentPath = null
                                        editingDeck = null
                                        showCreateSheet = true
                                    },
                                    secondaryActionLabel = "Import .apkg",
                                    onSecondaryAction = onImportApkg,
                                )
                            }
                        }

                        else -> {
                            LazyColumn(
                                modifier = Modifier
                                    .fillMaxSize()
                                    .padding(innerPadding)
                                    .testTag("decks.list"),
                                contentPadding = PaddingValues(horizontal = 14.dp, vertical = 8.dp),
                                verticalArrangement = Arrangement.spacedBy(8.dp),
                            ) {
                                items(
                                    items = uiState.visibleNodes,
                                    key = { it.id },
                                ) { node ->
                                    val isCollapsed = node.path in uiState.collapsedPaths
                                    val isSelected = isDualPane &&
                                        node.deck != null &&
                                        node.deck.id == uiState.selectedDeckId

                                    DeckTreeRow(
                                        node = node,
                                        isCollapsed = isCollapsed,
                                        isSelected = isSelected,
                                        onToggleCollapse = { viewModel.toggleCollapse(node.path) },
                                        onClick = {
                                            val deck = node.deck
                                            if (deck != null) {
                                                openDeck(deck.id)
                                            } else {
                                                viewModel.toggleCollapse(node.path)
                                            }
                                        },
                                        onStudy = {
                                            node.deck?.let { onStartStudy(it.id, null, null) }
                                        },
                                        onCustomStudy = {
                                            node.deck?.let { customStudyTarget = it.id to it.name }
                                        },
                                        onOptions = {
                                            node.deck?.let { optionsDeckId = it.id }
                                        },
                                        onEdit = {
                                            node.deck?.let { summary ->
                                                editingDeck = uiState.decksById[summary.id]
                                                showCreateSheet = true
                                            }
                                        },
                                        onNewSubdeck = {
                                            editingDeck = null
                                            createParentPath = node.path
                                            showCreateSheet = true
                                        },
                                        onDelete = { nodePendingDelete = node },
                                    )
                                }
                            }
                        }
                    }
                }
            }
        },
        detailPane = {
            AnimatedPane {
                val activeDeckId = navigator.currentDestination?.content
                    ?: uiState.selectedDeckId
                LaunchedEffect(activeDeckId) {
                    if (activeDeckId != null && uiState.selectedDeckId != activeDeckId) {
                        viewModel.selectDeck(activeDeckId)
                    }
                }
                if (activeDeckId != null && uiState.summaries.any { it.id == activeDeckId }) {
                    DeckDetailPane(
                        deckId = activeDeckId,
                        deck = uiState.decksById[activeDeckId],
                        summary = uiState.summaries.firstOrNull { it.id == activeDeckId },
                        node = DeckTreeBuilder.findNode(activeDeckId, uiState.roots),
                        allSummaries = uiState.summaries,
                        cards = if (uiState.selectedDeckId == activeDeckId) {
                            uiState.selectedDeckCards
                        } else {
                            emptyList()
                        },
                        isLoading = uiState.isLoadingCards && uiState.selectedDeckId == activeDeckId,
                        showBackButton = !isDualPane,
                        services = services,
                        onBack = {
                            if (navigator.canNavigateBack(BackNavigationBehavior.PopUntilContentChange)) {
                                navigator.navigateBack(BackNavigationBehavior.PopUntilContentChange)
                            }
                        },
                        onStartStudy = onStartStudy,
                        onOpenSubdeck = ::openDeck,
                        onAddCard = onAddCard,
                        onEditCard = onEditCard,
                        onDeleteCard = viewModel::deleteCard,
                        onToggleCardSuspended = viewModel::toggleCardSuspended,
                        onRefresh = viewModel::refresh,
                        onDeckDeleted = {
                            val deletedIds = DeckTreeBuilder.findNode(activeDeckId, uiState.roots)
                                ?.subtreeDeckIds
                                ?.toSet()
                                ?: setOf(activeDeckId)
                            if (uiState.selectedDeckId in deletedIds) {
                                viewModel.selectDeck(null)
                            }
                            while (navigator.canNavigateBack(BackNavigationBehavior.PopUntilContentChange) &&
                                navigator.currentDestination?.content in deletedIds
                            ) {
                                navigator.navigateBack(BackNavigationBehavior.PopUntilContentChange)
                            }
                        },
                    )
                } else {
                    Box(
                        modifier = Modifier
                            .fillMaxSize()
                            .background(colors.bg),
                        contentAlignment = Alignment.Center,
                    ) {
                        RemEmptyState(
                            icon = Icons.Outlined.Style,
                            title = "Select a deck",
                            subtitle = "Choose any deck on the left to inspect cards, configure FSRS options, or launch Custom Study.",
                        )
                    }
                }
            }
        },
    )

    if (showCreateSheet) {
        DeckEditorSheet(
            existingDeck = editingDeck,
            initialParentPath = createParentPath,
            availableParentPaths = availableParentPaths,
            onDismiss = {
                showCreateSheet = false
                editingDeck = null
                createParentPath = null
            },
            onCreate = { name, parentPath, color, icon ->
                viewModel.createDeck(name, parentPath, color, icon)
            },
            onUpdate = { deckId, name, color, iconPatch ->
                viewModel.updateDeckMeta(deckId, name, color, iconPatch)
            },
        )
    }

    val activeOptionsDeckId = optionsDeckId
    if (activeOptionsDeckId != null) {
        DeckOptionsSheet(
            deckId = activeOptionsDeckId,
            allSummaries = uiState.summaries,
            engine = services.engine,
            syncCoordinator = services.syncCoordinator,
            widgetRefreshTrigger = services.widgetRefreshTrigger,
            onDismiss = { optionsDeckId = null },
            onSaved = { viewModel.refresh() },
            onDeleted = {
                val deletedIds = DeckTreeBuilder.findNode(activeOptionsDeckId, uiState.roots)
                    ?.subtreeDeckIds
                    ?.toSet()
                    ?: setOf(activeOptionsDeckId)
                viewModel.refresh()
                if (uiState.selectedDeckId in deletedIds) {
                    viewModel.selectDeck(null)
                }
                while (navigator.canNavigateBack(BackNavigationBehavior.PopUntilContentChange) &&
                    navigator.currentDestination?.content in deletedIds
                ) {
                    navigator.navigateBack(BackNavigationBehavior.PopUntilContentChange)
                }
            },
        )
    }

    val activeCustomStudy = customStudyTarget
    if (activeCustomStudy != null) {
        CustomStudySheet(
            deckName = activeCustomStudy.second,
            onDismiss = { customStudyTarget = null },
            onStart = { mode, amount ->
                onStartStudy(activeCustomStudy.first, mode, amount)
            },
        )
    }

    val deletingNode = nodePendingDelete
    if (deletingNode != null) {
        val copy = remember(deletingNode) { DeckTreeBuilder.describeDelete(deletingNode) }
        RemConfirmDialog(
            title = copy.title,
            message = copy.message,
            confirmLabel = copy.confirmLabel,
            destructive = true,
            onDismiss = { nodePendingDelete = null },
            onConfirm = {
                val target = deletingNode
                val deletedIds = target.subtreeDeckIds.toSet()
                nodePendingDelete = null
                scope.launch {
                    viewModel.deleteDeckOrTree(target)
                    while (navigator.canNavigateBack(BackNavigationBehavior.PopUntilContentChange) &&
                        navigator.currentDestination?.content in deletedIds
                    ) {
                        navigator.navigateBack(BackNavigationBehavior.PopUntilContentChange)
                    }
                }
            },
        )
    }
}

@Composable
private fun DeckTreeRow(
    node: DeckTreeNode,
    isCollapsed: Boolean,
    isSelected: Boolean,
    onToggleCollapse: () -> Unit,
    onClick: () -> Unit,
    onStudy: () -> Unit,
    onCustomStudy: () -> Unit,
    onOptions: () -> Unit,
    onEdit: () -> Unit,
    onNewSubdeck: () -> Unit,
    onDelete: () -> Unit,
) {
    val colors = RemThemeTokens.colors
    var menuExpanded by remember { mutableStateOf(false) }
    val indent = (node.depth.coerceAtMost(4) * 16).dp
    val isVirtual = node.deck == null

    Surface(
        modifier = Modifier
            .fillMaxWidth()
            .padding(start = indent)
            .clip(RoundedCornerShape(RemLayout.radiusMd))
            .clickable(onClick = onClick)
            .testTag("decks.row.${node.id}"),
        shape = RoundedCornerShape(RemLayout.radiusMd),
        color = if (isSelected) colors.accentTint else colors.surface,
        border = BorderStroke(
            width = if (isSelected) 1.5.dp else 1.dp,
            color = if (isSelected) colors.accent else colors.border,
        ),
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 10.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            if (node.children.isNotEmpty()) {
                IconButton(
                    onClick = onToggleCollapse,
                    modifier = Modifier
                        .size(28.dp)
                        .testTag("decks.toggle.${node.path}"),
                ) {
                    Icon(
                        imageVector = if (isCollapsed) {
                            Icons.Outlined.ExpandMore
                        } else {
                            Icons.Outlined.ExpandLess
                        },
                        contentDescription = if (isCollapsed) "Expand ${node.label}" else "Collapse ${node.label}",
                        tint = colors.muted,
                        modifier = Modifier.size(18.dp),
                    )
                }
            } else {
                Spacer(modifier = Modifier.width(6.dp))
            }

            if (isVirtual) {
                Box(
                    modifier = Modifier
                        .size(34.dp)
                        .clip(RoundedCornerShape(9.dp))
                        .background(colors.surfaceInset),
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(
                        imageVector = Icons.Outlined.Folder,
                        contentDescription = null,
                        tint = colors.muted,
                        modifier = Modifier.size(18.dp),
                    )
                }
            } else {
                RemDeckBadge(
                    colorHex = node.deck?.color,
                    icon = node.deck?.icon,
                    size = 34.dp,
                )
            }

            Spacer(modifier = Modifier.width(10.dp))

            Column(
                modifier = Modifier.weight(1f),
                verticalArrangement = Arrangement.spacedBy(2.dp),
            ) {
                Text(
                    text = node.label,
                    style = MaterialTheme.typography.titleSmall.copy(fontWeight = FontWeight.SemiBold),
                    color = colors.text,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                val subtitle = buildString {
                    append("${node.totalCards} ${if (node.totalCards == 1u) "card" else "cards"}")
                    if (node.subdeckCount > 0) {
                        append(" · ${node.subdeckCount} ${if (node.subdeckCount == 1) "subdeck" else "subdecks"}")
                    }
                }
                Text(
                    text = subtitle,
                    style = MaterialTheme.typography.bodySmall,
                    color = colors.muted,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }

            if (node.dueCount > 0u) {
                Surface(
                    shape = RoundedCornerShape(RemLayout.radiusSm),
                    color = colors.accentTint,
                ) {
                    Text(
                        text = "${node.dueCount}",
                        style = MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.SemiBold),
                        color = colors.accent,
                        modifier = Modifier.padding(horizontal = 8.dp, vertical = 3.dp),
                    )
                }
                Spacer(modifier = Modifier.width(4.dp))
            }

            Box {
                IconButton(
                    onClick = { menuExpanded = true },
                    modifier = Modifier
                        .size(32.dp)
                        .testTag("decks.menu.${node.id}"),
                ) {
                    Icon(
                        imageVector = Icons.Outlined.MoreVert,
                        contentDescription = "Deck options for ${node.label}",
                        tint = colors.muted,
                        modifier = Modifier.size(18.dp),
                    )
                }
                DropdownMenu(
                    expanded = menuExpanded,
                    onDismissRequest = { menuExpanded = false },
                ) {
                    if (!isVirtual) {
                        DropdownMenuItem(
                            text = { Text("Study") },
                            leadingIcon = { Icon(Icons.Outlined.PlayArrow, contentDescription = null) },
                            onClick = {
                                menuExpanded = false
                                onStudy()
                            },
                        )
                        DropdownMenuItem(
                            text = { Text("Custom Study") },
                            leadingIcon = { Icon(Icons.Outlined.Style, contentDescription = null) },
                            onClick = {
                                menuExpanded = false
                                onCustomStudy()
                            },
                        )
                        DropdownMenuItem(
                            text = { Text("Deck Options") },
                            leadingIcon = { Icon(Icons.Outlined.Tune, contentDescription = null) },
                            onClick = {
                                menuExpanded = false
                                onOptions()
                            },
                        )
                        DropdownMenuItem(
                            text = { Text("Edit Name & Icon") },
                            leadingIcon = { Icon(Icons.Outlined.Edit, contentDescription = null) },
                            onClick = {
                                menuExpanded = false
                                onEdit()
                            },
                        )
                    }
                    DropdownMenuItem(
                        text = { Text("New Subdeck") },
                        leadingIcon = { Icon(Icons.Outlined.CreateNewFolder, contentDescription = null) },
                        onClick = {
                            menuExpanded = false
                            onNewSubdeck()
                        },
                    )
                    DropdownMenuItem(
                        text = {
                            Text(
                                text = if (node.subdeckCount > 0 || isVirtual) "Delete Tree" else "Delete Deck",
                                color = colors.danger,
                            )
                        },
                        leadingIcon = {
                            Icon(
                                imageVector = Icons.Outlined.DeleteOutline,
                                contentDescription = null,
                                tint = colors.danger,
                            )
                        },
                        onClick = {
                            menuExpanded = false
                            onDelete()
                        },
                    )
                }
            }

            if (!isVirtual) {
                Icon(
                    imageVector = Icons.Outlined.ChevronRight,
                    contentDescription = null,
                    tint = colors.faint,
                    modifier = Modifier.size(18.dp),
                )
            }
        }
    }
}
