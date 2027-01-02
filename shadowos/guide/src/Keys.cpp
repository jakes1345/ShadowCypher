#include "Keys.h"

QVector<Key> openingKeys() {
    return {
        {"D", "D", "All apps", "Type a few letters of a name, then press Enter.",
         {"wofi", "--show", "drun"}},
        {"B", "B", "Web browser", "LibreWolf, set up to keep trackers out.",
         {"sh", "-c", "librewolf || firefox"}},
        {"E", "E", "Your files", "Arrow keys move, Enter opens, Q leaves.",
         {"shadow-term", "-e", "yazi"}},
        {"Enter", "Return", "Terminal", "For typing commands.",
         {"shadow-term"}},
        {"I", "I", "Settings", "Wi-Fi, sound, updates and the rest.",
         {"shadow-settings"}},
    };
}

QVector<Key> windowKeys() {
    return {
        {"Q", "Q", "Close the window you are in", "", {}},
        {"F", "F", "Make it fill the screen, and back", "", {}},
        {"Tab", "TAB", "Go to the next desktop", "", {}},
        {"Esc", "ESCAPE", "Lock, restart or shut down", "", {}},
        {"F1", "F1", "Open this guide again", "", {}},
    };
}
