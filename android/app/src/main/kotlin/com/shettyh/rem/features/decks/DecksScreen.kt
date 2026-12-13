package com.shettyh.rem.features.decks

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Add
import androidx.compose.material.icons.outlined.CreateNewFolder
import androidx.compose.material.icons.outlined.DeleteOutline
import androidx.compose.material.icons.outlined.Download
import androidx.compose.material.icons.outlined.Edit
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
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewmodel.compose.viewModel
import com.shettyh.rem.contracts.LocalRemAppServices
import com.shettyh.rem.contracts.RemAppServices
import com.shettyh.rem.ffi.CustomStudyModeModel
import com.shettyh.rem.ffi.DeckModel
import com.shettyh.rem.ui.components.RemConfirmDialog
import com.shettyh.rem.ui.components.RemEmptyState
import com.shettyh.rem.ui.components.RemGroupedDivider
import com.shettyh.rem.ui.components.RemGroupedSection
import com.shettyh.rem.ui.components.RemReadableContainer
import com.shettyh.rem.ui.theme.LocalShowRailNavigation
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
    val compact = LocalConfiguration.current.screenWidthDp < 360 || LocalDensity.current.fontScale >= 1.35f
    val showRailNavigation = LocalShowRailNavigation.current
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

    val showTreeGutter = remember(uiState.roots) {
        uiState.roots.any { it.children.isNotEmpty() }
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
                    containerColor = colors.groupedBg,
                    topBar = {
                        TopAppBar(
                            title = {
                                Text(
                                    text = "Decks",
                                    style = if (compact) MaterialTheme.typography.headlineMedium else MaterialTheme.typography.displaySmall,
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
                                        tint = colors.text,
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
                                        tint = colors.text,
                                    )
                                }
                                if (!showRailNavigation) {
                                    IconButton(
                                        onClick = onOpenSettings,
                                        modifier = Modifier.testTag("decks.settingsButton"),
                                    ) {
                                        Icon(
                                            imageVector = Icons.Outlined.Settings,
                                            contentDescription = "Settings",
                                            tint = colors.text,
                                        )
                                    }
                                }
                            },
                            colors = TopAppBarDefaults.topAppBarColors(
                                containerColor = colors.groupedBg,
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
                            val listContent: @Composable () -> Unit = {
                                LazyColumn(
                                    modifier = Modifier
                                        .fillMaxSize()
                                        .testTag("decks.list"),
                                    contentPadding = PaddingValues(
                                        start = 16.dp,
                                        end = 16.dp,
                                        top = 8.dp,
                                        bottom = 28.dp,
                                    ),
                                    verticalArrangement = Arrangement.spacedBy(if (compact) 16.dp else 24.dp),
                                ) {
                                    item(key = "decks_section") {
                                        RemGroupedSection(
                                            modifier = Modifier.testTag("decks.treeSection"),
                                        ) {
                                            uiState.visibleNodes.forEachIndexed { index, node ->
                                                val isCollapsed = node.path in uiState.collapsedPaths
                                                val isSelected = isDualPane &&
                                                    node.deck != null &&
                                                    node.deck.id == uiState.selectedDeckId

                                                DecksTreeItemRow(
                                                    node = node,
                                                    showTreeGutter = showTreeGutter,
                                                    isCollapsed = isCollapsed,
                                                    isSelected = isSelected,
                                                    showChevron = !isDualPane,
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

                                                if (index < uiState.visibleNodes.lastIndex) {
                                                    val nextNode = uiState.visibleNodes[index + 1]
                                                    RemGroupedDivider(
                                                        startIndent = deckTreeDividerIndent(nextNode, showTreeGutter),
                                                    )
                                                }
                                            }
                                        }
                                    }

                                    item(key = "actions_section") {
                                        RemGroupedSection {
                                            DeckListActionRow(
                                                icon = Icons.Outlined.Add,
                                                label = "New Deck",
                                                onClick = {
                                                    createParentPath = null
                                                    editingDeck = null
                                                    showCreateSheet = true
                                                },
                                                testTag = "decks.action.newDeck",
                                            )
                                            RemGroupedDivider(startIndent = 50.dp)
                                            DeckListActionRow(
                                                icon = Icons.Outlined.Download,
                                                label = "Import .apkg",
                                                onClick = onImportApkg,
                                                testTag = "decks.action.importApkg",
                                            )
                                        }
                                    }
                                }
                            }

                            if (isDualPane) {
                                Box(
                                    modifier = Modifier
                                        .fillMaxSize()
                                        .padding(innerPadding),
                                ) {
                                    listContent()
                                }
                            } else {
                                RemReadableContainer(
                                    modifier = Modifier
                                        .fillMaxSize()
                                        .padding(innerPadding),
                                ) {
                                    listContent()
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
                            .background(colors.groupedBg),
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
private fun DecksTreeItemRow(
    node: DeckTreeNode,
    showTreeGutter: Boolean,
    isCollapsed: Boolean,
    isSelected: Boolean,
    showChevron: Boolean,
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
    val isVirtual = node.deck == null

    QuietDeckTreeRow(
        node = node,
        showTreeGutter = showTreeGutter,
        isCollapsed = isCollapsed,
        onToggleCollapse = onToggleCollapse,
        onClick = onClick,
        rowTestTag = "decks.row.${node.id}",
        toggleTestTag = "decks.toggle.${node.path}",
        studyTestTag = node.deck?.let { "decks.study.${it.id}" },
        isSelected = isSelected,
        onStudyDue = if (!isVirtual && node.dueCount > 0u) onStudy else null,
        showChevron = showChevron,
        trailingContent = {
            Box {
                IconButton(
                    onClick = { menuExpanded = true },
                    modifier = Modifier
                        .size(48.dp)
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
        },
    )
}

@Composable
private fun DeckListActionRow(
    icon: ImageVector,
    label: String,
    onClick: () -> Unit,
    testTag: String,
) {
    val colors = RemThemeTokens.colors
    val actionTint = if (colors.isDark) colors.easy else colors.accent
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onClick)
            .padding(horizontal = 16.dp, vertical = 13.dp)
            .testTag(testTag),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(
            imageVector = icon,
            contentDescription = null,
            tint = actionTint,
            modifier = Modifier.size(20.dp),
        )
        Spacer(modifier = Modifier.width(12.dp))
        Text(
            text = label,
            style = MaterialTheme.typography.titleSmall.copy(fontWeight = FontWeight.Medium),
            color = actionTint,
        )
    }
}
