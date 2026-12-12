#pragma once
#include <QButtonGroup>
#include <QHash>
#include <QPushButton>
#include <QRadioButton>
#include <QVBoxLayout>
#include <QWidget>
#include "../DiskUtil.h"
#include "../InstallState.h"

class DiskPage : public QWidget {
    Q_OBJECT
public:
    explicit DiskPage(InstallState* state, QWidget* parent = nullptr);
    bool validate();
    void refresh();

protected:
    bool eventFilter(QObject* watched, QEvent* event) override;

private:
    InstallState* m_state;
    QButtonGroup* m_group;
    QVBoxLayout*  m_diskList;
    QPushButton*  m_refreshBtn;
    QHash<QObject*, QRadioButton*> m_cards;     // a disk's card, and the button on it
};
