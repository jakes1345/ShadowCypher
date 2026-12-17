#include "DiskPage.h"
#include "../theme.h"
#include "../ui.h"
#include <QEvent>
#include <QHBoxLayout>
#include <QLabel>
#include <QMessageBox>
#include <QMouseEvent>
#include <QPushButton>
#include <QRadioButton>

static QString cardStyle(bool selected) {
    return QString("QWidget#disk { background:%1; border:1px solid %2; border-radius:10px; }")
        .arg(selected ? Theme::BG_CARD : Theme::BG_SURFACE,
             selected ? Theme::ACCENT : Theme::BORDER_DIM);
}

DiskPage::DiskPage(InstallState* state, QWidget* parent)
    : QWidget(parent), m_state(state)
{
    auto* lay = new QVBoxLayout(this);
    lay->setContentsMargins(48, 40, 48, 40);
    lay->setSpacing(16);

    Ui::addHeader(lay, "STEP 2 — DISK", "Choose the disk",
        "ShadowOS takes the whole disk: a small partition for starting up, and the rest for the system.");
    lay->addWidget(Ui::danger("Everything on the disk you choose is deleted. This cannot be undone."));

    m_group    = new QButtonGroup(this);
    m_diskList = new QVBoxLayout;
    m_diskList->setSpacing(8);
    lay->addLayout(m_diskList);

    m_refreshBtn = new QPushButton("Look for disks again");
    auto* refreshBtn = m_refreshBtn;
    refreshBtn->setCursor(Qt::PointingHandCursor);
    refreshBtn->setStyleSheet(QString(
        "QPushButton { background:transparent; border:1px solid %1;"
        " border-radius:6px; padding:6px 16px; color:%1; font-size:11px; }"
        "QPushButton:hover { background:rgba(0,224,164,0.08); }"
        "QPushButton:focus { border-color:%2; color:%2; }"
    ).arg(Theme::TEXT_SEC, Theme::ACCENT));
    connect(refreshBtn, &QPushButton::clicked, this, &DiskPage::refresh);
    auto* btnRow = new QHBoxLayout;
    btnRow->addWidget(refreshBtn);
    btnRow->addStretch();
    lay->addLayout(btnRow);
    lay->addStretch();

    refresh();
}

void DiskPage::refresh() {
    while (QLayoutItem* item = m_diskList->takeAt(0)) {
        delete item->widget();
        delete item;
    }
    for (QAbstractButton* b : m_group->buttons()) m_group->removeButton(b);
    m_cards.clear();

    QString error;
    const auto disks = DiskUtil::listDisks(&error);
    if (disks.isEmpty()) {
        m_state->disk.clear();
        m_diskList->addWidget(Ui::hint(error.isEmpty()
            ? "No disk was found. If the disk is external, connect it and look again."
            : error));
        return;
    }

    bool stillThere = false;
    QWidget* previous = nullptr;
    for (const auto& d : disks) {
        const bool usable = d.problem.isEmpty();

        auto* card = new QWidget;
        card->setObjectName("disk");
        card->setStyleSheet(cardStyle(false));
        auto* cl = new QHBoxLayout(card);
        cl->setContentsMargins(14, 12, 14, 12);
        cl->setSpacing(12);

        auto* rb = new QRadioButton;
        rb->setEnabled(usable);
        rb->setStyleSheet(QString(
            "QRadioButton { background:transparent; }"
            "QRadioButton::indicator { width:16px; height:16px; border-radius:9px;"
            " border:2px solid %1; background:transparent; }"
            "QRadioButton::indicator:focus { border-color:%3; }"
            "QRadioButton::indicator:checked { background:%2; border-color:%2; }"
        ).arg(Theme::TEXT_DIM, Theme::ACCENT, Theme::TEXT_PRI));
        m_group->addButton(rb);
        if (usable) {
            // A click anywhere on the card chooses the disk.
            card->setCursor(Qt::PointingHandCursor);
            card->installEventFilter(this);
            m_cards.insert(card, rb);
            // Tab reaches the disks in their order, then the button below.
            if (previous) setTabOrder(previous, rb);
            previous = rb;
        }

        auto* text = new QVBoxLayout;
        text->setSpacing(2);
        auto* name = new QLabel(d.name());
        name->setStyleSheet(QString("font-size:14px;font-weight:700;color:%1;background:transparent;")
                            .arg(usable ? Theme::TEXT_PRI : Theme::TEXT_SEC));
        QStringList details{d.path};
        if (!d.transport.isEmpty()) details << d.transport.toUpper();
        if (d.removable) details << "removable";
        auto* sub = new QLabel(usable ? details.join("  ·  ")
                                      : details.join("  ·  ") + "  ·  cannot be used: " + d.problem);
        sub->setWordWrap(true);
        sub->setStyleSheet(QString("font-size:11px;color:%1;background:transparent;")
                           .arg(usable ? Theme::TEXT_SEC : Theme::WARNING));
        text->addWidget(name);
        text->addWidget(sub);

        auto* size = new QLabel(d.sizeText());
        size->setStyleSheet(QString("font-size:14px;font-weight:700;color:%1;background:transparent;")
                            .arg(usable ? Theme::ACCENT : Theme::TEXT_DIM));

        cl->addWidget(rb);
        cl->addLayout(text, 1);
        cl->addWidget(size);

        const DiskInfo disk = d;
        connect(rb, &QRadioButton::toggled, this, [this, disk, card](bool checked) {
            card->setStyleSheet(cardStyle(checked));
            if (checked) {
                m_state->disk      = disk.path;
                m_state->diskLabel = disk.label();
            }
        });
        if (usable && m_state->disk == d.path) {
            rb->setChecked(true);
            stillThere = true;
        }
        m_diskList->addWidget(card);
    }
    if (previous) setTabOrder(previous, m_refreshBtn);
    if (!stillThere) m_state->disk.clear();
}

bool DiskPage::eventFilter(QObject* watched, QEvent* event) {
    if (event->type() == QEvent::MouseButtonRelease
        && static_cast<QMouseEvent*>(event)->button() == Qt::LeftButton) {
        if (QRadioButton* rb = m_cards.value(watched)) {
            rb->setChecked(true);
            rb->setFocus(Qt::MouseFocusReason);
            return true;
        }
    }
    return QWidget::eventFilter(watched, event);
}

bool DiskPage::validate() {
    if (m_state->disk.isEmpty()) {
        QMessageBox::warning(this, "No disk chosen", "Choose the disk to install to.");
        return false;
    }
    return true;
}
