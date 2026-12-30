package com.cdcloud.medarchive.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Card
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp

@Composable
fun ListRowSkeleton(
    thumbnailSize: Dp = 48.dp,
    thumbnailShape: Shape = RoundedCornerShape(8.dp),
    showThumbnail: Boolean = true,
    trailingSlot: Boolean = true,
    footerSlot: Boolean = false,
    contentPadding: PaddingValues = PaddingValues(12.dp),
    itemHeight: Dp = 72.dp,
    modifier: Modifier = Modifier
) {
    val color = MaterialTheme.colorScheme.surfaceVariant
    Card(
        modifier = modifier
            .fillMaxWidth()
            .height(itemHeight)
            .clearAndSetSemantics { contentDescription = "正在加载列表" }
    ) {
        Column(
            modifier = Modifier.fillMaxSize().padding(contentPadding),
            verticalArrangement = Arrangement.spacedBy(if (footerSlot) 6.dp else 0.dp)
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                if (showThumbnail) {
                    Box(Modifier.size(thumbnailSize).background(color, thumbnailShape))
                }
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Box(Modifier.fillMaxWidth(0.56f).height(16.dp).background(color, RoundedCornerShape(4.dp)))
                    Box(Modifier.fillMaxWidth(0.84f).height(12.dp).background(color, RoundedCornerShape(4.dp)))
                }
                if (trailingSlot) {
                    Box(Modifier.size(20.dp).background(color, RoundedCornerShape(6.dp)))
                }
            }
            if (footerSlot) {
                Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.CenterEnd) {
                    Box(Modifier.size(width = 132.dp, height = 32.dp).background(color, RoundedCornerShape(6.dp)))
                }
            }
        }
    }
}
