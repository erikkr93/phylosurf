import 'dart:collection';

import '../data/taxon_filter.dart';
import '../data/taxonomy_database.dart';
import 'cladogram_models.dart';

/// Extracts a bounded taxonomic subtree from [TaxonomyRepository] starting at
/// [config.rootTaxId] and stopping at [config.targetRank].
///
/// Skipped-rank rule: if a lineage crosses past [config.targetRank] without
/// hitting it (e.g. `order -> genus` when targeting `family`), children strictly
/// below the target rank are excluded so the branch ends at the last node above
/// the target rank.
class CladogramExtractor {
  const CladogramExtractor._();

  static CladogramExtractionResult extract({
    required TaxonomyRepository repository,
    required CladogramExportConfig config,
  }) {
    final rootNode = repository.getNode(config.rootTaxId);
    if (rootNode == null) {
      throw StateError('Taxon ${config.rootTaxId} not found in database.');
    }

    final targetRankLower = config.targetRank.trim().toLowerCase();
    final targetOrder = taxonomicRankOrder(targetRankLower);
    if (targetOrder == null) {
      throw ArgumentError.value(
        config.targetRank,
        'targetRank',
        'Unknown taxonomic rank',
      );
    }

    final speciesOrder = taxonomicRankOrder('species')!;
    final effectiveMaxTips = config.maxTips.clamp(10, 15000);
    final maxVisitedNodes = effectiveMaxTips * 14;

    final root = CladogramTreeNode(
      taxId: rootNode.taxId,
      scientificName: rootNode.scientificName.isNotEmpty
          ? rootNode.scientificName
          : 'TaxID ${rootNode.taxId}',
      rank: rootNode.rank,
    );

    final rootRankOrder = taxonomicRankOrder(rootNode.rank);
    final rootAtOrBelowTarget =
        rootRankOrder != null && rootRankOrder >= targetOrder;

    var truncatedByCap = false;

    if (!rootAtOrBelowTarget) {
      final nonSpecificClause = config.hideNonSpecific
          ? nonSpecificSqlExclusionClause('scientific_name')
          : '';
      final subspeciesClause = config.hideSubspecies
          ? infraspecificRankSqlExclusionClause('rank')
          : '';

      final childrenStmt = repository.db.prepare('''
        SELECT tax_id, rank, scientific_name
        FROM nodes
        WHERE parent_tax_id = ? AND tax_id != parent_tax_id
          $nonSpecificClause
          $subspeciesClause
        ORDER BY scientific_name COLLATE NOCASE ASC;
      ''');

      try {
        final visited = <int>{root.taxId};
        final queue = Queue<CladogramTreeNode>()..add(root);
        var currentTipCount = 1;
        var visitedNodeCount = 1;

        while (queue.isNotEmpty) {
          final current = queue.removeFirst();

          if (current.taxId != root.taxId) {
            final currentOrder = taxonomicRankOrder(current.rank);
            if (currentOrder != null && currentOrder >= targetOrder) {
              // Reached target rank: terminal tip.
              continue;
            }
          }

          if (config.hideSubspecies) {
            final rankLower = current.rank.trim().toLowerCase();
            final currentOrder = taxonomicRankOrder(rankLower);
            if (rankLower == 'species' ||
                (currentOrder != null && currentOrder >= speciesOrder)) {
              continue;
            }
          }

          final rows = childrenStmt.select([current.taxId]);
          if (rows.isEmpty) continue;

          final eligible = <CladogramTreeNode>[];
          var skippedBelowTarget = 0;

          for (final row in rows) {
            final childTaxId = row['tax_id'] as int;
            if (visited.contains(childTaxId)) continue;

            final childRank = row['rank'] as String;
            final childOrder = taxonomicRankOrder(childRank);

            // Skipped-rank rule: exclude children strictly below target rank.
            if (childOrder != null && childOrder > targetOrder) {
              skippedBelowTarget++;
              continue;
            }

            final sciName = row['scientific_name'] as String;
            eligible.add(
              CladogramTreeNode(
                taxId: childTaxId,
                scientificName:
                    sciName.isNotEmpty ? sciName : 'TaxID $childTaxId',
                rank: childRank,
              ),
            );
          }

          if (eligible.isEmpty) {
            if (skippedBelowTarget > 0) {
              current.endedAboveTarget = true;
            }
            continue;
          }

          final deltaTips = eligible.length - 1;
          if (currentTipCount + deltaTips > effectiveMaxTips ||
              visitedNodeCount + eligible.length > maxVisitedNodes) {
            truncatedByCap = true;
            if (identical(current, root) && current.children.isEmpty) {
              // If the root itself has more direct children than the cap, keep
              // the first `effectiveMaxTips` so the preview is still useful.
              final takeCount = effectiveMaxTips.clamp(1, eligible.length);
              for (var i = 0; i < takeCount; i++) {
                final child = eligible[i];
                visited.add(child.taxId);
                current.children.add(child);
                visitedNodeCount++;
              }
              currentTipCount = current.children.length;
              // Do not expand children further since we are already at cap.
              break;
            }
            // Leave `current` unexpanded as a clade tip so sibling branches stay
            // balanced and intact.
            continue;
          }

          for (final child in eligible) {
            visited.add(child.taxId);
            current.children.add(child);
            visitedNodeCount++;
          }
          currentTipCount += deltaTips;

          for (final child in eligible) {
            final childOrder = taxonomicRankOrder(child.rank);
            if (childOrder == null || childOrder < targetOrder) {
              queue.add(child);
            }
          }
        }
      } finally {
        childrenStmt.close();
      }
    }

    if (config.collapseMonotypicUnranked) {
      _collapseMonotypicUnranked(root, isRoot: true);
    }

    final metrics = _finalizeTreeMetrics(
      root,
      ladderize: config.ladderize,
    );

    _assignDepthAndCladeColors(root);

    if (config.showCommonNames) {
      _populateCommonNames(repository, root);
    }

    return CladogramExtractionResult(
      root: root,
      totalNodes: metrics.totalNodes,
      tipCount: metrics.tipCount,
      maxDepth: metrics.maxDepth,
      truncatedByCap: truncatedByCap,
      skippedRankLeafCount: metrics.skippedRankLeafCount,
    );
  }

  static void _collapseMonotypicUnranked(
    CladogramTreeNode node, {
    required bool isRoot,
  }) {
    for (var i = 0; i < node.children.length; i++) {
      var child = node.children[i];
      _collapseMonotypicUnranked(child, isRoot: false);
      while (child.children.length == 1 &&
          taxonomicRankOrder(child.rank) == null) {
        child = child.children.single;
      }
      node.children[i] = child;
    }
  }

  static ({
    int totalNodes,
    int tipCount,
    int maxDepth,
    int skippedRankLeafCount,
  }) _finalizeTreeMetrics(
    CladogramTreeNode node, {
    required bool ladderize,
  }) {
    if (node.isLeaf) {
      node.tipCount = 1;
      node.maxSubtreeDepth = 0;
      return (
        totalNodes: 1,
        tipCount: 1,
        maxDepth: 0,
        skippedRankLeafCount: node.endedAboveTarget ? 1 : 0,
      );
    }

    var totalNodes = 1;
    var tipCount = 0;
    var maxChildDepth = 0;
    var skippedCount = 0;

    for (final child in node.children) {
      final sub = _finalizeTreeMetrics(child, ladderize: ladderize);
      totalNodes += sub.totalNodes;
      tipCount += sub.tipCount;
      if (sub.maxDepth + 1 > maxChildDepth) {
        maxChildDepth = sub.maxDepth + 1;
      }
      skippedCount += sub.skippedRankLeafCount;
    }

    if (ladderize && node.children.length > 1) {
      node.children.sort((a, b) {
        final byTips = b.tipCount.compareTo(a.tipCount);
        if (byTips != 0) return byTips;
        return a.scientificName.toLowerCase().compareTo(
              b.scientificName.toLowerCase(),
            );
      });
    }

    node.tipCount = tipCount;
    node.maxSubtreeDepth = maxChildDepth;

    return (
      totalNodes: totalNodes,
      tipCount: tipCount,
      maxDepth: maxChildDepth,
      skippedRankLeafCount: skippedCount,
    );
  }

  static void _assignDepthAndCladeColors(CladogramTreeNode root) {
    // Find the first branching node (if root has a single-child stem) so
    // clade coloring still distinguishes major sub-clades cleanly.
    var colorOrigin = root;
    while (colorOrigin.children.length == 1 &&
        !colorOrigin.children.single.isLeaf) {
      colorOrigin = colorOrigin.children.single;
    }

    void walk(CladogramTreeNode node, int depth, int inheritedColor) {
      node.depth = depth;
      node.cladeColorIndex = inheritedColor;
      if (identical(node, colorOrigin)) {
        for (var i = 0; i < node.children.length; i++) {
          walk(node.children[i], depth + 1, i);
        }
      } else {
        for (final child in node.children) {
          walk(child, depth + 1, inheritedColor);
        }
      }
    }

    walk(root, 0, -1);
  }

  static void _populateCommonNames(
    TaxonomyRepository repository,
    CladogramTreeNode root,
  ) {
    final nodesById = <int, CladogramTreeNode>{};
    void collect(CladogramTreeNode n) {
      nodesById[n.taxId] = n;
      for (final c in n.children) {
        collect(c);
      }
    }

    collect(root);
    final ids = nodesById.keys.toList(growable: false);
    if (ids.isEmpty) return;

    const chunkSize = 400;
    for (var start = 0; start < ids.length; start += chunkSize) {
      final end =
          (start + chunkSize < ids.length) ? start + chunkSize : ids.length;
      final slice = ids.sublist(start, end);
      final placeholders = List.filled(slice.length, '?').join(', ');
      final rows = repository.db.select(
        '''
        SELECT tax_id, name_txt, name_class
        FROM names
        WHERE tax_id IN ($placeholders)
          AND LOWER(name_class) IN ('genbank common name', 'common name')
        ORDER BY
          CASE LOWER(name_class)
            WHEN 'genbank common name' THEN 0
            ELSE 1
          END,
          name_txt COLLATE NOCASE ASC;
        ''',
        slice,
      );
      for (final row in rows) {
        final taxId = row['tax_id'] as int;
        final node = nodesById[taxId];
        if (node == null || node.commonName != null) continue;
        final text = (row['name_txt'] as String).trim();
        if (text.isNotEmpty) {
          node.commonName = text;
        }
      }
    }
  }

  /// Resolves the effective canonical rank order for a taxon, falling back to
  /// its nearest ranked ancestor if the taxon itself is unranked (`clade` /
  /// `no rank`).
  static int resolveEffectiveRankOrder(
    TaxonomyRepository repository,
    int taxId,
  ) {
    final lineage = repository.getLineage(taxId);
    for (var i = lineage.length - 1; i >= 0; i--) {
      final order = taxonomicRankOrder(lineage[i].rank);
      if (order != null) {
        return order;
      }
    }
    return 0;
  }
}
