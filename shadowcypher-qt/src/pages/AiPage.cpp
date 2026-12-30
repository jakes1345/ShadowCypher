#include "AiPage.h"
#include <QVBoxLayout>
#include <QHBoxLayout>
#include <QScrollBar>
#include <QKeyEvent>
#include <QDateTime>
#include <QStandardPaths>

AiPage::AiPage(IpcClient* ipc, QWidget* parent) : QWidget(parent), m_ipc(ipc) {
    buildUi();
    if (m_ipc) {
        connect(m_ipc, &IpcClient::resultReady, this, &AiPage::onIpcResult);
        connect(m_ipc, &IpcClient::errorOccurred, this, &AiPage::onIpcError);
        connect(m_ipc, &IpcClient::connected, this, [this]() {
            m_modelReqId = m_ipc->call("get_ai_model");
        });
        connect(m_ipc, &IpcClient::disconnected, this, [this]() {
            if (!m_waiting) return;
            m_chatReqId = -1;
            setWaiting(false);
            appendMessage("SYSTEM", "Lost the connection to the daemon before the answer came. Ask again once it reconnects.");
        });
    }
}

void AiPage::buildUi() {
    auto* lay = new QVBoxLayout(this);
    lay->setContentsMargins(20, 14, 20, 14);
    lay->setSpacing(10);

    // ── Header row ──────────────────────────────────────────────────
    auto* header = new QHBoxLayout;
    auto* title = new QLabel;
    title->setText("<span style='font-weight:900;font-size:16px;color:#8b5cf6;"
                   "letter-spacing:2px;'>AI ASSISTANT</span>");
    title->setTextFormat(Qt::RichText);
    header->addWidget(title);

    header->addStretch();

    m_modelLabel = new QLabel("Model: connecting…");
    m_modelLabel->setStyleSheet("color: #475569; font-family: 'JetBrains Mono'; "
                                "font-size: 10px; letter-spacing: 1px;");
    header->addWidget(m_modelLabel);
    lay->addLayout(header);

    // ── Chat view ────────────────────────────────────────────────────
    m_chatView = new QTextEdit;
    m_chatView->setReadOnly(true);
    m_chatView->setStyleSheet(R"(
        QTextEdit {
            background: #060810; color: #cbd5e1;
            border: 1px solid rgba(255,255,255,0.06); border-radius: 10px;
            font-family: "Inter", sans-serif; font-size: 13px;
            padding: 12px;
        }
    )");
    lay->addWidget(m_chatView, 1);

    // ── Input row ────────────────────────────────────────────────────
    auto* inputRow = new QHBoxLayout;
    m_input = new QLineEdit;
    m_input->setPlaceholderText("Ask about network anomalies, CVEs, counter-intel findings…");
    m_input->setStyleSheet(R"(
        QLineEdit {
            background: #111827; color: #e2e8f0;
            border: 1px solid rgba(139,92,246,0.25); border-radius: 8px;
            font-size: 13px; padding: 10px 14px;
        }
        QLineEdit:focus { border-color: rgba(139,92,246,0.6); }
    )");
    connect(m_input, &QLineEdit::returnPressed, this, &AiPage::sendMessage);
    inputRow->addWidget(m_input, 1);

    m_sendBtn = new QPushButton("SEND");
    m_sendBtn->setStyleSheet(R"(
        QPushButton {
            background: rgba(139,92,246,0.15); border: 1px solid rgba(139,92,246,0.4);
            color: #8b5cf6; font-family: 'JetBrains Mono'; font-size: 11px; letter-spacing: 1px;
            padding: 10px 20px; border-radius: 8px; font-weight: 700;
        }
        QPushButton:hover { background: rgba(139,92,246,0.25); }
        QPushButton:disabled { color: #334155; border-color: #1e293b; }
    )");
    connect(m_sendBtn, &QPushButton::clicked, this, &AiPage::sendMessage);
    inputRow->addWidget(m_sendBtn);
    lay->addLayout(inputRow);

    // Welcome message
    m_chatView->setHtml(
        "<div style='color:#334155;font-family:JetBrains Mono;font-size:11px;"
        "text-align:center;padding:40px 20px;'>"
        "SHADOW AI ASSISTANT<br><br>"
        "<span style='font-size:10px;color:#1e293b;'>"
        "Runs on your own Ollama server; nothing leaves this machine<br>"
        "It only sees what you type: paste scan output to ask about it"
        "</span>"
        "</div>"
    );
}

void AiPage::sendMessage() {
    QString text = m_input->text().trimmed();
    if (text.isEmpty() || m_waiting) return;
    if (!m_ipc || !m_ipc->isConnected()) {
        appendMessage("SYSTEM", "Daemon not connected — AI requires daemon connection or direct Ollama setup.");
        return;
    }

    m_input->clear();
    appendMessage("YOU", text);
    setWaiting(true);
    m_chatReqId = m_ipc->call("ai_chat", {{"message", text}});
}

void AiPage::onIpcResult(int id, QJsonObject result) {
    if (id == m_chatReqId) {
        m_chatReqId = -1;
        setWaiting(false);
        QString response = result.value("response").toString();
        if (response.isEmpty()) response = result.value("error").toString("No response from AI");
        appendMessage("SHADOW", response);
        if (result.contains("model"))
            m_modelLabel->setText("Model: " + result.value("model").toString());
    } else if (id == m_modelReqId) {
        const QString model = result.value("model").toString();
        if (model != "ollama-unavailable")
            m_modelLabel->setText("Model: " + model);
        else if (!QStandardPaths::findExecutable("shadowos-ai-setup").isEmpty())
            // ShadowOS: AI is off until somebody asks for it.
            m_modelLabel->setText("AI is off. To set it up, run: shadowos-ai-setup");
        else
            m_modelLabel->setText("Model: Ollama not reachable");
    }
}

void AiPage::onIpcError(int id, QString message) {
    if (id != m_chatReqId) return;
    m_chatReqId = -1;
    setWaiting(false);
    appendMessage("SYSTEM", "The AI could not answer: " + message);
}

void AiPage::appendMessage(const QString& role, const QString& content) {
    QString ts   = QDateTime::currentDateTime().toString("HH:mm");
    QString roleColor = (role == "YOU") ? "#00d4ff"
                      : (role == "SHADOW") ? "#8b5cf6"
                      : "#334155";
    QString bg   = (role == "YOU") ? "rgba(0,212,255,0.04)" : "rgba(139,92,246,0.04)";

    QString html = QString(
        "<div style='margin:6px 0;padding:10px 14px;background:%1;"
        "border-radius:8px;border-left:3px solid %2;'>"
        "<span style='color:%2;font-family:JetBrains Mono;font-size:10px;"
        "letter-spacing:1px;font-weight:700;'>%3</span>"
        "<span style='color:#334155;font-size:10px;margin-left:8px;'>%4</span>"
        "<div style='color:#cbd5e1;margin-top:6px;line-height:1.6;'>%5</div>"
        "</div>"
    ).arg(bg, roleColor, role, ts,
          content.toHtmlEscaped().replace("\n", "<br>"));

    m_chatView->append(html);
    m_chatView->verticalScrollBar()->setValue(m_chatView->verticalScrollBar()->maximum());
}

void AiPage::setWaiting(bool waiting) {
    m_waiting = waiting;
    m_sendBtn->setEnabled(!waiting);
    m_sendBtn->setText(waiting ? "…" : "SEND");
    m_input->setEnabled(!waiting);
    if (waiting)
        appendMessage("SYSTEM", "Thinking… a local model can take a minute or two.");
}
