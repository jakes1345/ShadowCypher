#pragma once
#include <QCheckBox>
#include <QLabel>
#include <QLineEdit>
#include <QWidget>
#include "../InstallState.h"

class EncryptPage : public QWidget {
    Q_OBJECT
public:
    explicit EncryptPage(InstallState* state, QWidget* parent = nullptr);
    bool validate();
    void save();
    void refresh();     // the keyboard layout may have changed since the page was built
    void forget();

private:
    InstallState* m_state;
    QCheckBox*    m_enableBox;
    QLineEdit*    m_pass1;
    QLineEdit*    m_pass2;
    QCheckBox*    m_show;
    QLabel*       m_layoutNote;
    QWidget*      m_fields;
    QLabel*       m_offNote;
};
