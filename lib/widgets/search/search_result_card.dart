import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:transito/global/providers/search_provider.dart';
import 'package:transito/models/api/transito/onemap/onemap_search.dart';
import 'package:transito/models/app/app_typography.dart';
import 'package:transito/global/services/analytics_service.dart';

class SearchResultCard extends StatelessWidget {
  const SearchResultCard({super.key, required this.searchData, this.onTap});

  final OneMapSearchData searchData;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final searchProvider = Provider.of<SearchProvider>(context, listen: false);

    return InkWell(
      onTap: () {
        searchProvider.addRecentSearch(searchData);
        AnalyticsService.capture('search_result_opened', {'type': 'place'});
        onTap?.call();
      },
      customBorder: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
      ),
      child: Ink(
        height: 88,
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surfaceContainer,
          borderRadius: BorderRadius.circular(12),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              searchData.name,
              overflow: TextOverflow.fade,
              maxLines: 1,
              softWrap: false,
              style: AppTypography.cardTitle,
            ),
            const SizedBox(height: 4),
            Text(
              searchData.address,
              maxLines: 2,
              style: AppTypography.labelSmall,
            ),
          ],
        ),
      ),
    );
  }
}
