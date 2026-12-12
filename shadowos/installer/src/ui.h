#pragma once
// The pieces every page is built from.
#include <QFrame>
#include <QLabel>
#include <QLineEdit>
#include <QString>
#include <QVBoxLayout>
#include <QWidget>
#include "theme.h"

namespace Ui {

inline QString entryStyle() {
    return QString(
        "QLineEdit, QComboBox { background:%1; border:1px solid rgba(255,255,255,0.10);"
        " border-radius:8px; padding:9px 12px; color:#E6EDF3; font-size:13px; }"
        "QLineEdit:focus, QComboBox:focus { border-color:%2; }"
        "QComboBox::drop-down { border:none; width:28px; }"
        "QComboBox QAbstractItemView { background:%1; color:#E6EDF3;"
        " selection-background-color:rgba(0,224,164,0.18); border:1px solid rgba(255,255,255,0.10); }"
    ).arg(Theme::BG_SURFACE, Theme::ACCENT);
}

// The small heading, the title and the one-paragraph explanation on top of a page.
inline void addHeader(QVBoxLayout* lay, const QString& tag, const QString& title, const QString& sub) {
    auto* tagLbl = new QLabel(tag);
    tagLbl->setStyleSheet(QString("font-size:9px;font-weight:800;letter-spacing:5px;"
                                  "color:%1;font-family:'JetBrains Mono',monospace;").arg(Theme::ACCENT));
    auto* titleLbl = new QLabel(title);
    titleLbl->setStyleSheet("font-size:28px;font-weight:900;color:#E6EDF3;");
    titleLbl->setWordWrap(true);
    auto* subLbl = new QLabel(sub);
    subLbl->setStyleSheet(QString("font-size:13px;color:%1;").arg(Theme::TEXT_SEC));
    subLbl->setWordWrap(true);
    auto* divider = new QFrame;
    divider->setFrameShape(QFrame::HLine);
    divider->setStyleSheet("border: none; border-top: 1px solid rgba(0,224,164,0.12);");
    lay->addWidget(tagLbl);
    lay->addWidget(titleLbl);
    lay->addWidget(subLbl);
    lay->addWidget(divider);
}

// A boxed note. rgb is "255,221,0" for a caution, "248,113,113" for a warning.
inline QLabel* note(const QString& text, const char* color, const char* rgb) {
    auto* lbl = new QLabel(text);
    lbl->setWordWrap(true);
    lbl->setStyleSheet(QString(
        "font-size:12px;color:%1;background:rgba(%2,0.06);"
        "border:1px solid rgba(%2,0.30);border-radius:7px;padding:10px 14px;"
    ).arg(color, rgb));
    return lbl;
}
inline QLabel* caution(const QString& text) { return note(text, Theme::WARNING, "255,221,0"); }
inline QLabel* danger(const QString& text)  { return note(text, Theme::DANGER, "248,113,113"); }

inline QLabel* hint(const QString& text) {
    auto* lbl = new QLabel(text);
    lbl->setWordWrap(true);
    lbl->setStyleSheet(QString("font-size:11px;color:%1;").arg(Theme::TEXT_SEC));
    return lbl;
}

// A labelled input.
inline QWidget* field(const QString& label, QWidget* input) {
    auto* box = new QWidget;
    auto* lay = new QVBoxLayout(box);
    lay->setContentsMargins(0, 0, 0, 0);
    lay->setSpacing(4);
    auto* lbl = new QLabel(label);
    lbl->setStyleSheet(QString("font-size:11px;font-weight:600;color:%1;").arg(Theme::TEXT_SEC));
    lay->addWidget(lbl);
    lay->addWidget(input);
    return box;
}

// Overwrite a secret before letting go of it. Qt may still hold copies it made
// on the way; this clears the ones the installer owns.
inline void forget(QString& secret) {
    secret.fill(QChar(0));
    secret.clear();
}
inline void forget(QLineEdit* edit) {
    edit->setText(QString(edit->text().size(), QChar(' ')));
    edit->clear();
}

} // namespace Ui
