import Foundation

/// The first words after installation (owner 27.11.2026): the first click on the button starts the first dialog —
/// Clodex says a prepared greeting in the system's language with what it can do, and only then asks for the
/// microphone (so the request comes when its reason is clear). Prepared texts, not the model's: no sign-in is needed
/// yet. {stop} is the first stop word. English for a language without its own text.
enum Greeting {
    static let KEY = "greeted"

    static var due: Bool { !UserDefaults.standard.bool(forKey: KEY) }
    static func done() { UserDefaults.standard.set(true, forKey: KEY) }

    static var text: String { text(for: Defaults.language) }

    /// The greeting in a language (English without its own text): also the voices' Listen sample (owner 27.11.2026:
    /// a longer text than «Clodex»).
    static func text(for language: String) -> String {
        let raw = TEXTS[String(language.prefix(2)).lowercased()] ?? TEXTS["en"]!
        return raw.replacingOccurrences(of: "{stop}", with: StopWords.first)
    }

    /// Added when nothing can listen yet: a speech model is downloading.
    static var downloading: String { DOWNLOADING[Defaults.language] ?? DOWNLOADING["en"]! }

    static let DOWNLOADING: [String: String] = [
        "en": "Your Mac has no speech recognizer for this language, so I've started downloading one; I'll listen once it's ready.",
        "ru": "Для этого языка на вашем маке нет распознавания речи, поэтому я поставил модель на закачку и начну слушать, как только она будет готова.",
        "uk": "Для цієї мови на вашому маку немає розпізнавання мовлення, тож я поставив модель на завантаження і почну слухати, щойно вона буде готова.",
        "de": "Ihr Mac hat für diese Sprache keine Spracherkennung, deshalb lade ich ein Modell herunter; ich höre zu, sobald es bereit ist.",
        "fr": "Votre Mac n'a pas de reconnaissance vocale pour cette langue : je télécharge un modèle et j'écouterai dès qu'il sera prêt.",
        "es": "Tu Mac no tiene reconocimiento de voz para este idioma, así que he empezado a descargar un modelo; escucharé en cuanto esté listo.",
        "it": "Il tuo Mac non ha il riconoscimento vocale per questa lingua, quindi sto scaricando un modello; ascolterò appena sarà pronto.",
        "pt": "O seu Mac não tem reconhecimento de voz para este idioma, por isso comecei a transferir um modelo; vou ouvir assim que estiver pronto.",
        "pl": "Twój Mac nie ma rozpoznawania mowy dla tego języka, więc pobieram model; zacznę słuchać, gdy będzie gotowy.",
        "zh": "你的 Mac 没有这种语言的语音识别，所以我开始下载一个模型；准备好后我就开始听。",
        "ja": "この Mac にはこの言語の音声認識がないため、モデルのダウンロードを始めました。準備ができたら聞き始めます。",
    ]

    /// The stop word a new install uses, by the system's language (owner 28.11.2026: «приём» for Russian): a radio
    /// operator's «over», said at the end of a request.
    static let STOP_WORDS: [String: String] = [
        "en": "over", "ru": "приём", "uk": "прийом", "de": "kommen", "fr": "à vous", "es": "cambio", "it": "passo",
        "pt": "câmbio", "pl": "odbiór", "zh": "完毕", "ja": "どうぞ",
    ]

    static var stopWord: String { STOP_WORDS[String(Defaults.language.prefix(2)).lowercased()] ?? "over" }

    /// The owner's request a counter of the button's menu sends into the dialog (owner 30.11.2026: «a click only sends
    /// that I want to discuss the notices or the open questions»; the notices' one asks to read them out, owner 30.11.2026; the questions' one too, owner 30.11.2026: «the same fault as the notices' one»),
    /// in his language.
    /// The menu's one counter (owner 01.12.2026: «notices and open questions are the same thing for me: one button»),
    /// sent as the owner's own request.
    static func counter() -> String {
        COUNTER[String(Speaker.ownerLanguage.prefix(2)).lowercased()] ?? COUNTER["en"]!
    }

    static let COUNTER: [String: String] = [
        "en": "What notices and open questions are there for me? Read them out.",
        "ru": "Какие есть уведомления и открытые вопросы для меня? Зачитай их.",
        "uk": "Які є сповіщення та відкриті питання для мене? Зачитай їх.",
        "de": "Welche Mitteilungen und offenen Fragen gibt es für mich? Lies sie mir vor.",
        "fr": "Quelles notifications et questions ouvertes y a-t-il pour moi ? Lis-les-moi.",
        "es": "¿Qué avisos y preguntas abiertas hay para mí? Léemelos.",
        "it": "Quali notifiche e domande aperte ci sono per me? Leggimele.",
        "pt": "Que avisos e perguntas em aberto há para mim? Lê-mos.",
        "pl": "Jakie są dla mnie powiadomienia i otwarte pytania? Przeczytaj je.",
        "zh": "有哪些给我的通知和未解决问题？请读给我听。",
        "ja": "私宛ての通知と未解決の質問はありますか？読み上げてください。",
    ]

    /// The menu's «Watch Clodex» when no session has watched yet: Clodex asks at once where to create one (owner
    /// 02.12.2026: the model took 9 s to ask). Each language: the question for both agents, the one for one ({app}),
    /// the buttons In Claude, In Codex, Not now. In the language the owner speaks, as the counter's request (03.12.2026:
    /// in the system's, English, it was asked a Russian-speaking owner in English).
    static func watchWhere(claude: Bool, codex: Bool) -> (question: String, options: [String]) {
        let t = WATCH_WHERE[String(Speaker.ownerLanguage.prefix(2)).lowercased()] ?? WATCH_WHERE["en"]!
        if claude && codex { return (t[0], [t[2], t[3], t[4]]) }
        return (t[1].replacingOccurrences(of: "{app}", with: claude ? "Claude" : "Codex"), [claude ? t[2] : t[3], t[4]])
    }

    static let WATCH_WHERE: [String: [String]] = [
        "en": ["Where shall I create the session that watches Clodex: in Claude or in Codex?", "Shall I create a session that watches Clodex in {app}?", "In Claude", "In Codex", "Not now"],
        "ru": ["Где создать сессию мониторинга Clodex: в Claude или в Codex?", "Создать сессию мониторинга Clodex в {app}?", "В Claude", "В Codex", "Не сейчас"],
        "uk": ["Де створити сесію моніторингу Clodex: у Claude чи в Codex?", "Створити сесію моніторингу Clodex у {app}?", "У Claude", "У Codex", "Не зараз"],
        "de": ["Wo soll ich die Sitzung anlegen, die Clodex überwacht: in Claude oder in Codex?", "Soll ich in {app} eine Sitzung anlegen, die Clodex überwacht?", "In Claude", "In Codex", "Nicht jetzt"],
        "fr": ["Où créer la session qui surveille Clodex : dans Claude ou dans Codex ?", "Créer dans {app} une session qui surveille Clodex ?", "Dans Claude", "Dans Codex", "Pas maintenant"],
        "es": ["¿Dónde creo la sesión que vigila Clodex: en Claude o en Codex?", "¿Creo en {app} una sesión que vigile Clodex?", "En Claude", "En Codex", "Ahora no"],
        "it": ["Dove creo la sessione che sorveglia Clodex: in Claude o in Codex?", "Creo in {app} una sessione che sorvegli Clodex?", "In Claude", "In Codex", "Non ora"],
        "pt": ["Onde crio a sessão que vigia o Clodex: no Claude ou no Codex?", "Crio no {app} uma sessão que vigie o Clodex?", "No Claude", "No Codex", "Agora não"],
        "pl": ["Gdzie utworzyć sesję, która monitoruje Clodex: w Claude czy w Codex?", "Utworzyć w {app} sesję, która monitoruje Clodex?", "W Claude", "W Codex", "Nie teraz"],
        "zh": ["在哪里创建监控 Clodex 的会话：Claude 还是 Codex？", "在 {app} 中创建监控 Clodex 的会话吗？", "在 Claude", "在 Codex", "以后再说"],
        "ja": ["Clodex を監視するセッションはどこに作りますか？Claude と Codex のどちらにしますか？", "{app} に Clodex を監視するセッションを作りますか？", "Claude で", "Codex で", "今はしない"],
    ]

    static let TEXTS: [String: String] = [
        "en": "Hi, I'm Clodex, a voice secretary for your AI agents, Claude and Codex. Talk to me: I'll show what I hear, pass your tasks on and tell you the results in a sentence or two. When you finish a request, say \u{201C}{stop}\u{201D}. Right-click my button for the menu. Now I'll ask for your microphone.",
        "ru": "Привет, я Clodex, голосовой секретарь для ваших ИИ-агентов, Claude и Codex. Говорите со мной: я покажу, что слышу, передам поручения и коротко расскажу результат. Закончив просьбу, скажите «{stop}». Меню — правой кнопкой по моей кнопке. Сейчас я попрошу доступ к микрофону.",
        "uk": "Привіт, я Clodex, голосовий секретар для ваших ШІ-агентів, Claude і Codex. Говоріть зі мною: я покажу, що чую, передам доручення і коротко розповім результат. Закінчивши прохання, скажіть «{stop}». Меню — правою кнопкою на моїй кнопці. Зараз я попрошу доступ до мікрофона.",
        "de": "Hallo, ich bin Clodex, ein Sprachsekretär für Ihre KI-Agenten Claude und Codex. Sprechen Sie mit mir: Ich zeige, was ich höre, gebe Ihre Aufgaben weiter und sage Ihnen die Ergebnisse in ein, zwei Sätzen. Am Ende einer Bitte sagen Sie „{stop}“. Ein Rechtsklick auf meinen Knopf öffnet das Menü. Jetzt bitte ich um Ihr Mikrofon.",
        "fr": "Bonjour, je suis Clodex, un secrétaire vocal pour vos agents d'IA, Claude et Codex. Parlez-moi : j'affiche ce que j'entends, je transmets vos tâches et je vous résume les résultats en une ou deux phrases. À la fin d'une demande, dites « {stop} ». Un clic droit sur mon bouton ouvre le menu. Je vais maintenant demander l'accès au micro.",
        "es": "Hola, soy Clodex, un secretario de voz para tus agentes de IA, Claude y Codex. Háblame: mostraré lo que oigo, pasaré tus tareas y te contaré los resultados en una o dos frases. Al terminar una petición, di «{stop}». Haz clic derecho en mi botón para el menú. Ahora te pediré el micrófono.",
        "it": "Ciao, sono Clodex, un segretario vocale per i tuoi agenti di IA, Claude e Codex. Parlami: mostro ciò che sento, passo i tuoi compiti e ti racconto i risultati in una o due frasi. Quando finisci una richiesta, di' «{stop}». Clic destro sul mio pulsante per il menu. Ora ti chiederò il microfono.",
        "pt": "Olá, sou o Clodex, um secretário de voz para os seus agentes de IA, Claude e Codex. Fale comigo: mostro o que ouço, passo as suas tarefas e conto os resultados em uma ou duas frases. Ao terminar um pedido, diga “{stop}”. Clique com o botão direito no meu botão para o menu. Agora vou pedir o microfone.",
        "pl": "Cześć, jestem Clodex, głosowy sekretarz Twoich agentów AI, Claude i Codex. Mów do mnie: pokażę, co słyszę, przekażę zadania i krótko opowiem o wynikach. Kończąc prośbę, powiedz „{stop}”. Prawy przycisk na moim przycisku otwiera menu. Teraz poproszę o dostęp do mikrofonu.",
        "zh": "你好，我是 Clodex，你的 AI 代理 Claude 和 Codex 的语音秘书。和我说话：我会显示我听到的内容，转交你的任务，并用一两句话告诉你结果。说完请求后，请说“{stop}”。右键点击我的按钮打开菜单。现在我会请求使用麦克风。",
        "ja": "こんにちは、Clodex です。AI エージェントの Claude と Codex のための音声秘書です。話しかけてください。聞こえた内容を表示し、依頼を渡し、結果を一、二文でお伝えします。依頼の最後に「{stop}」と言ってください。ボタンを右クリックするとメニューが開きます。これからマイクの使用をお願いします。",
    ]
}
