"""Write the two Finder positions in the staging folder without launching Finder."""
import sys
from pathlib import Path

from ds_store import DSStore

root = Path(sys.argv[1])
with DSStore.open(str(root / '.DS_Store'), 'w+') as layout:
    volume = layout['.']
    volume['vSrn'] = ('long', 1)
    volume['icvl'] = ('type', 'icnv')
    volume['bwsp'] = {
        'WindowBounds': '{{220, 180}, {500, 254}}',
        'ShowToolbar': False,
        'ShowStatusBar': False,
        'ShowPathbar': False,
        'ShowSidebar': False,
        'ContainerShowSidebar': False,
        'ShowTabView': False,
        'PreviewPaneVisibility': False,
    }
    # Keep Finder's light/dark background and native application labels.
    volume['icvp'] = {
        'viewOptionsVersion': 1,
        'backgroundType': 0,
        'arrangeBy': 'none',
        'gridSpacing': 100.0,
        'iconSize': 112.0,
        'textSize': 14.0,
        'labelOnBottom': True,
        'showItemInfo': False,
        'showIconPreview': False,
    }
    layout['Time Back.app']['Iloc'] = (132, 108)
    layout['Applications']['Iloc'] = (368, 108)
