#pragma once
#include <QString>
#include <QStringList>
#include <QVector>

// A key of the desktop as the guide shows it. The tests look every one of them
// up in the desktop's configuration, so the guide cannot teach a key that does
// nothing.
struct Key {
    QString press;      // what is held with the Windows key: "D", "Enter"
    QString bound;      // the same in hyprland.lua: "D", "Return"
    QString title;      // what it does, in a few words
    QString text;       // one line more
    QStringList run;    // what its button starts; empty: it has no button
};

// The ones to open things with, and the ones to get around with.
QVector<Key> openingKeys();
QVector<Key> windowKeys();
