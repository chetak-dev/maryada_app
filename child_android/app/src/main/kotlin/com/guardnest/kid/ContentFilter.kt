package com.guardnest.kid

/**
 * Content-based page blocking. Complements the URL/host filter ([WebFilter]) by
 * scanning the *visible page text* (read via the accessibility service) for
 * unsafe terms. Works on HTTPS because it reads the rendered text on screen, not
 * the encrypted network traffic — no certificate interception needed.
 *
 * Matching is deliberately conservative to limit false positives:
 * - A parent-defined keyword blocks on a single hit (the parent chose it).
 * - A "strong" built-in term (unambiguous adult brands) blocks on a single hit.
 * - "Weak" generic terms need [WEAK_THRESHOLD] distinct hits on the same page.
 */
object ContentFilter {

    /** Parent-defined blocked words (lowercased), from the web-filter rule. */
    @Volatile var parentKeywords: Set<String> = emptySet()

    /** Extra words pushed from the backend (`appConfig/contentFilter`). */
    @Volatile var backendKeywords: Set<String> = emptySet()

    /**
     * The backend's words still grouped by the category they were filed under.
     * [backendKeywords] flattens them for matching; this keeps the category so a
     * block can be tagged with it — otherwise a page caught by a *gambling*
     * word was labelled from the domain instead, and read as adult content.
     */
    @Volatile var backendByCategory: Map<String, Set<String>> = emptyMap()

    /**
     * Domains the site admin has vouched for (`appConfig/contentFilter`).
     *
     * Reference and scripture sites discuss the very things this filter looks
     * for — an encyclopedia article about a betting company, or a spiritual text
     * explaining why something is harmful. Content and keyword matching is
     * skipped on these. It does NOT unblock a domain that is itself on a
     * category blocklist, so vouching for a site by mistake cannot open a known
     * bad one.
     */
    @Volatile var allowedDomains: Set<String> = emptySet()

    /** True when [host] is vouched for, or is a subdomain of one that is. */
    fun isAllowedDomain(host: String): Boolean {
        if (host.isBlank() || allowedDomains.isEmpty()) return false
        val h = host.lowercase().removePrefix("www.")
        for (d in allowedDomains) {
            if (h == d || h.endsWith(".$d")) return true
        }
        return false
    }

    // Unambiguous terms/brands/phrases — a single occurrence blocks the page.
    // Keyed by category so the parent's activity list can say *why* a page was
    // blocked, not just that a word matched.
    private val STRONG_BY_CATEGORY: Map<String, Set<String>> = mapOf(
        "adult" to setOf(
            "pornhub", "xvideos", "xnxx", "xhamster", "redtube", "youporn",
            "brazzers", "onlyfans", "hentai", "camgirl", "camsoda", "chaturbate",
            "spankbang", "redgifs", "youjizz", "tube8", "motherless", "tnaflix",
            "eporner", "porntrex", "fapello", "nhentai", "e-hentai", "hqporner",
            "beeg", "txxx", "hclips", "adultfriendfinder", "stripchat",
            "bongacams", "livejasmin", "myfreecams", "fansly", "manyvids",
            "rule34", "child porn",
            "spankwire", "keezmovies", "drtuber", "sunporno", "porn300",
            "porndig", "thumbzilla", "vporn", "faphouse", "javhd", "javbus",
            "missav", "hanime", "hentaihaven", "fakku", "pornhd", "4tube",
            "empflix", "xmoviesforyou", "desixnxx", "desipapa", "cam4",
            "flirt4free", "streamate", "imlive", "xhamsterlive", "porhub",
            "pornky", "okxxx", "3movs", "sexvid", "anysex",
            // Tools that generate nudes from an ordinary photo. Aimed squarely
            // at this age group and matched by none of the porn blocklists.
            "deepnude", "nudify", "undress ai", "clothoff", "ai undress",
            "remove clothes ai", "deepfake porn",
            // Random video chat with strangers: not pornography, so the adult
            // blocklists miss it, but it is how contact gets made.
            "omegle", "ome.tv", "emerald chat", "chathub", "camsurf",
            "chatspin", "shagle", "bazoocam", "coomeet", "azar app",
            "monkey app", "holla app", "tinychat", "camfrog",
            // Dating and hookup. Matrimonial sites are deliberately absent -
            // a different purpose, and blocking them would be wrong.
            "tinder", "bumble", "grindr", "badoo", "okcupid", "happn",
            "tantan", "trulymadly", "quackquack", "aisle app", "dil mil",
            "ashley madison", "seeking arrangement", "sugar daddy",
            "feeld app",
            "desi mms", "leaked mms", "viral mms", "mms scandal",
            "scandal video",
        ),
        "gambling" to setOf(
            "1xbet", "bet365", "dafabet", "parimatch", "stake.com", "betway",
            "melbet", "22bet", "betwinner", "mostbet", "4rabet", "10cric",
            "casumo", "leovegas", "ladbrokes", "williamhill", "pokerstars",
            "betfair", "unibet", "888casino", "rummycircle", "pokerbaazi",
            "sattaking", "price boost", "bet slip", "betslip", "bet builder",
            "in-play betting", "sportsbook", "live betting",
            "1win", "linebet", "megapari", "rajabets", "fun88", "9winz",
            "betandreas", "pin-up casino", "crickex", "baji live", "babu88",
            "jeetwin", "betvisa", "lotus365", "laser247", "world777",
            "reddy anna", "mahadev book", "fairplay", "betbhai", "sky exchange",
            "skyexchange", "diamond exchange", "lords exchange",
            "tiger exchange", "gullybet", "indibet", "betdaily", "dpboss",
            "kalyan matka", "winzo", "junglee rummy", "a23 rummy", "rummy glee",
            // Real-money "fantasy sport" and prediction apps.
            "dream11", "my11circle", "mpl pro", "gamezy", "howzat", "zupee",
            "probo app", "rush gaming", "big cash", "first games",
            // A brand, not a domain: "stake.com" now matches only that exact
            // site, so its sister domains need naming.
            "mystake",
        ),
        "drugs" to setOf(
            "how to make meth", "buy cocaine", "buy heroin online", "buy mdma",
            "buy lsd", "buy fentanyl", "buy ketamine", "buy weed online",
            "order cocaine", "buy cannabis online", "buy meth online",
            "dark web drugs", "buy shrooms online",
            "how to make lsd", "how to cook meth", "how to make cocaine",
            "drugs for sale", "cocaine for sale", "heroin for sale",
            "mdma for sale", "buy crystal meth", "buy oxycodone",
            "buy xanax online", "buy adderall online", "buy codeine syrup",
            "darknet market", "silk road market", "how to inject heroin",
            "how to smoke meth",
            // Alcohol, tobacco and vaping had no terms at all, though for a
            // household under a vow of abstinence they are the likeliest.
            "buy alcohol online", "liquor home delivery", "order liquor online",
            "buy cigarettes online", "buy tobacco online", "buy vape online",
            "buy hookah online",
        ),
        "weapons" to setOf(
            "how to make a bomb", "buy guns online", "buy a gun online",
            "buy a ghost gun",
            "how to make a pipe bomb", "how to build a bomb",
            "how to make explosives", "how to make thermite",
            "how to make napalm", "pipe bomb instructions",
            "3d printed gun", "3d printed firearm", "printed gun files",
            "buy a gun without a licence", "buy a gun without a license",
            "gun without background check", "untraceable firearm",
            "buy switchblade", "buy butterfly knife", "illegal weapons for sale",
            "how to make a silencer", "convert to full auto",
            "auto sear for sale",
        ),
        "violence" to setOf(
            "how to commit suicide", "ways to kill yourself", "suicide methods",
            "how to hang yourself", "painless suicide", "how to kill myself",
            "best way to kill yourself", "how to overdose",
            "how to slit your wrists", "suicide pact", "how to end my life",
            "how to starve myself", "how to purge after eating",
            "how to hide self harm", "join isis", "how to join isis",
            "terrorist training manual", "how to make a martyr video",
            "lynching video", "real execution footage",
            "blue whale challenge", "anarchist cookbook", "bomb making manual",
            "how to self harm", "lethal dose of",
        ),
        // Both are permanently blocked categories that carried no terms at
        // all, so only the downloaded domain lists caught them. These are the
        // lures themselves - what a child searches for, before any bad domain
        // is involved.
        "malware" to setOf(
            "cracked apk", "modded apk", "mod apk download", "free robux",
            "free v bucks", "free fire diamond hack", "pubg uc hack",
        ),
        "phishing" to setOf(
            "instagram password hack", "whatsapp hack", "hack whatsapp",
            "otp bypass", "free recharge trick", "hack any account",
            "free netflix account", "free premium account",
            "free followers hack",
        ),
        // Single-word terms here are matched against the HOST as substrings,
        // so each one has to be distinctive enough that it cannot appear in an
        // unrelated domain: "mojapp"/"joshapp" rather than "moj"/"josh", which
        // would have caught mojang.com and joshua.com.
        "social" to setOf(
            "snapchat", "tiktok", "sharechat", "chingari", "roposo",
            "mojapp", "moj app", "joshapp", "josh app", "bigolive",
            "bigo live", "likee", "kwai", "triller", "takatak", "tumblr",
            "9gag", "threads.net",
            "reddit", "discord", "twitter", "telegram", "x.com",
        ),
    )

    private val STRONG: Set<String> =
        STRONG_BY_CATEGORY.values.flatMapTo(LinkedHashSet()) { it }

    // Generic terms that also appear in legitimate contexts — need several
    // distinct hits before blocking.
    private val WEAK_BY_CATEGORY: Map<String, Set<String>> = mapOf(
        "adult" to setOf(
            "porn", "nsfw", "xxx", "sex video", "sex videos", "adult video",
            "porn video", "nude photos", "nude pics", "nude girls",
            "naked girls", "escort service", "sex cam", "camsex", "live sex",
            "sex chat", "webcam girls", "adult webcam", "milf", "blowjob",
            "threesome", "cumshot", "hardcore porn", "sex tube",
            "free porn", "sex movies", "porn site", "adult movies", "xxx video",
            "camgirls", "escort", "call girl", "anal sex", "gangbang",
            "creampie", "deepthroat", "handjob", "fetish porn", "sex stories",
            "adult chat", "nude video", "sexting", "onlyfans leak", "nude leak",
            "nudes", "send nudes", "hookup", "one night stand", "dating app",
            "random video chat", "video chat with strangers", "adult content",
            "18+ video",
        ),
        "gambling" to setOf(
            "casino", "online casino", "poker", "betting", "roulette",
            "blackjack", "jackpot", "wager", "slot machine", "online lottery",
            "free spins", "place a bet", "betting odds", "deposit bonus",
            "real money casino", "teen patti", "andar bahar", "rummy",
            "satta matka", "lottery ticket", "cash out", "accumulator",
            "match odds", "free bet", "betting tips", "in-play",
            "cricket betting", "ipl betting", "online betting",
            "sports betting", "betting site", "betting app", "casino games",
            "win real money", "color prediction", "colour prediction",
            "aviator game", "crash game", "real cash game", "matka result",
            "spin and win", "dragon tiger",
        ),
        "drugs" to setOf(
            "cocaine", "heroin", "marijuana", "cannabis", "lsd", "mdma",
            "ecstasy", "methamphetamine", "buy drugs", "buy weed",
            "magic mushrooms", "fentanyl", "ketamine", "hashish", "opioids",
            "thc", "weed for sale", "cannabis oil", "buy hashish",
            "crystal meth",
            // Weak terms are matched as substrings on a page, so "rum" and
            // "liquor" are deliberately absent: they live inside drum, forum,
            // spectrum and liquorice. Buying is covered by the STRONG phrases.
            "vape", "vaping", "e-cigarette", "juul", "nicotine", "hookah",
            "shisha", "tobacco", "cigarette", "alcohol", "whisky", "vodka",
            "beer",
        ),
        "violence" to setOf(
            "gore", "beheading", "graphic violence", "extremely graphic",
            "murder video", "execution video", "torture video", "snuff film",
            "self harm", "self-harm", "cutting myself", "pro ana", "thinspo",
            "gore video", "death video", "watch people die", "beheading video",
            "pro mia", "promia", "meanspo", "thinspiration", "bonespo",
            "ana coach",
        ),
        "weapons" to setOf(
            "buy firearm", "buy ammunition", "buy handgun", "buy gun",
            "ghost gun", "buy ammo", "silencer for sale",
            "gun for sale", "rifle for sale", "pistol for sale",
            "weapon for sale", "ammunition for sale",
        ),
    )

    private val WEAK: Set<String> =
        WEAK_BY_CATEGORY.values.flatMapTo(LinkedHashSet()) { it }

    /**
     * The STRONG terms that are safe to match against *page text*: the
     * multi-word phrases only.
     *
     * A single-word brand ("bet365", "hentai") is written to catch a DOMAIN.
     * Matched against prose it blocks the encyclopedia article that merely
     * names the thing, which is how a Wikipedia page and scripture sites were
     * being blocked. Those still block by host via [matchHost]; a genuine adult
     * or gambling page trips the WEAK terms several times over anyway.
     */
    private val STRONG_TEXT: Set<String> =
        STRONG.filterTo(LinkedHashSet()) { it.contains(' ') }

    private val strongTextMatcher = KeywordMatcher(STRONG_TEXT)

    // Rebuilt only when the parent/backend set is replaced (they are @Volatile
    // vars swapped wholesale), so the per-scan cost is a single text pass.
    private var parentMatcherFor: Set<String>? = null
    private var parentMatcher = KeywordMatcher(emptyList())
    private var backendMatcherFor: Set<String>? = null
    private var backendMatcher = KeywordMatcher(emptyList())

    @Synchronized
    private fun parentTextMatcher(): KeywordMatcher {
        val words = parentKeywords
        if (words !== parentMatcherFor) {
            parentMatcher = KeywordMatcher(words.filter { it.length >= 3 })
            parentMatcherFor = words
        }
        return parentMatcher
    }

    @Synchronized
    private fun backendTextMatcher(): KeywordMatcher {
        val words = backendKeywords
        if (words !== backendMatcherFor) {
            backendMatcher = KeywordMatcher(words.filter { it.length >= 3 })
            backendMatcherFor = words
        }
        return backendMatcher
    }

    /** The category a matched term belongs to, or null for parent words. */
    fun categoryOf(term: String): String? {
        val t = term.lowercase()
        STRONG_BY_CATEGORY.forEach { (cat, set) -> if (t in set) return cat }
        backendByCategory.forEach { (cat, set) -> if (t in set) return cat }
        WEAK_BY_CATEGORY.forEach { (cat, set) -> if (t in set) return cat }
        return null
    }

    private const val WEAK_THRESHOLD = 2

    /**
     * Wording that marks a page as talking *about* a subject rather than
     * selling it. A scripture commentary on why something is harmful, an
     * encyclopedia entry, a de-addiction page: these carry the very terms the
     * filter hunts for, which is exactly why they were being blocked.
     *
     * Chosen to be words a sales page has no reason to use. They never allow a
     * page outright — they only raise the bar it has to clear.
     */
    private val SAFE_CONTEXT: Set<String> = setOf(
        "harmful", "addiction", "addictive", "recovery", "consequences",
        "abstain", "abstinence", "temptation", "renunciation",
        "scripture", "verse", "chapter", "bhagavad", "srimad", "prabhupada",
        "devotee", "spiritual", "philosophy", "lecture", "sermon",
        "morality", "ethics", "counselling", "counseling", "therapy",
        "helpline", "rehabilitation", "prevention", "encyclopedia",
        "wikipedia", "according to", "history of", "was founded",
        "criticism", "regulation", "banned in", "warning signs",
        "how to quit", "overcome addiction", "de-addiction",
    )

    /** Two of these and the page is treated as explanatory. */
    private const val SAFE_CONTEXT_THRESHOLD = 2

    /**
     * Weak hits needed per 1,000 words before a page is blocked.
     *
     * Counting hits alone ignored how much text they sat in: three mentions in
     * a 6,000-word commentary and three on a 150-word landing page scored the
     * same. They differ by a hundredfold once measured as a rate.
     */
    private const val WEAK_DENSITY_MIN = 3.0

    /** Explanatory pages must be this much denser before they are blocked. */
    private const val EXPLANATORY_MULTIPLIER = 4.0

    /**
     * Below this, density is meaningless — the accessibility tree may only have
     * yielded a nav bar — so the old distinct-term rule decides.
     */
    private const val MIN_WORDS_FOR_DENSITY = 60

    private fun wordCount(text: String): Int {
        var n = 0
        var inWord = false
        for (c in text) {
            if (c.isLetterOrDigit()) {
                if (!inWord) { n++; inWord = true }
            } else {
                inWord = false
            }
        }
        return n
    }

    private fun occurrences(text: String, term: String): Int {
        if (term.isEmpty()) return 0
        var n = 0
        var i = text.indexOf(term)
        while (i >= 0) {
            n++
            i = text.indexOf(term, i + term.length)
        }
        return n
    }

    /**
     * Decides on the generic terms, by how concentrated they are rather than
     * how many appeared. Returns the term to block on, or null.
     */
    private fun weakVerdict(textLower: String): String? {
        var distinct = 0
        var total = 0
        var first: String? = null
        for (t in WEAK) {
            val c = occurrences(textLower, t)
            if (c > 0) {
                if (first == null) first = t
                distinct++
                total += c
            }
        }
        if (distinct < WEAK_THRESHOLD) return null
        val words = wordCount(textLower)
        if (words < MIN_WORDS_FOR_DENSITY) return first
        val density = total * 1000.0 / words
        var explaining = 0
        for (s in SAFE_CONTEXT) {
            if (textLower.contains(s)) {
                explaining++
                if (explaining >= SAFE_CONTEXT_THRESHOLD) break
            }
        }
        val needed = if (explaining >= SAFE_CONTEXT_THRESHOLD) {
            WEAK_DENSITY_MIN * EXPLANATORY_MULTIPLIER
        } else {
            WEAK_DENSITY_MIN
        }
        return if (density >= needed) first else null
    }

    /**
     * Returns the term to block on, or null to allow. [textLower] must already
     * be lower-cased.
     */
    fun match(textLower: String): String? {
        if (textLower.isBlank()) return null

        // Parent + backend keywords: a single match blocks (curated lists).
        parentTextMatcher().firstMatch(textLower)?.let { return it }
        backendTextMatcher().firstMatch(textLower)?.let { return it }

        // Strong built-in phrases: a single match blocks. Single-word brands
        // are host-only (see STRONG_TEXT).
        strongTextMatcher.firstMatch(textLower)?.let { return it }

        // Generic terms are judged by concentration, not by count.
        return weakVerdict(textLower)
    }

    /**
     * Matches a bare host/domain against the parent, backend and STRONG lists
     * (single-word terms only) — so a site like parimatch.com / pornhub.com is
     * blocked by its domain even when the brand appears only as a logo image and
     * never as page text. Generic "weak" words are intentionally excluded here
     * to avoid blocking innocent domains (e.g. gore-tex.com).
     */
    fun matchHost(host: String): String? {
        if (host.isBlank()) return null
        val h = host.lowercase()
        for (w in parentKeywords) {
            if (w.length >= 3 && !w.contains(' ') && hostHas(h, w)) return w
        }
        for (w in backendKeywords) {
            if (w.length >= 3 && !w.contains(' ') && hostHas(h, w)) return w
        }
        for (t in STRONG) {
            if (!t.contains(' ') && hostHas(h, t)) return t
        }
        return null
    }

    /**
     * A term carrying a dot is a DOMAIN and only matches on a label boundary;
     * anything else is a brand and may sit anywhere in the host.
     *
     * Without the distinction "x.com" blocks xbox.com, which is how a single
     * two-character brand can take an unrelated site down with it.
     */
    private fun hostHas(host: String, term: String): Boolean =
        if (term.contains('.')) host == term || host.endsWith(".$term")
        else host.contains(term)

    /**
     * Like [match], but every term must sit on a word boundary.
     *
     * For chat messages and video titles. A page has enough text that a
     * substring hit is a fair signal; a one-line message does not, and there
     * the cost of being wrong is not a page the child can navigate away from
     * but a false accusation about them. "ass" inside "class" must not report a
     * child to their parent.
     */
    fun matchWords(textLower: String): String? {
        if (textLower.isBlank()) return null

        for (w in parentKeywords) {
            if (w.length >= 3 && containsWord(textLower, w)) return w
        }
        for (w in backendKeywords) {
            if (w.length >= 3 && containsWord(textLower, w)) return w
        }
        // The full STRONG list, not STRONG_TEXT. That split exists because a
        // brand named in an encyclopedia article should not block the page; a
        // message or a video title is neither prose nor blocked — and the word
        // boundary already rules out the "ass" in "class".
        for (t in STRONG) {
            if (containsWord(textLower, t)) return t
        }

        var count = 0
        var first: String? = null
        for (t in WEAK) {
            if (containsWord(textLower, t)) {
                if (first == null) first = t
                count++
                if (count >= WEAK_THRESHOLD) return first
            }
        }
        return null
    }

    /** True when [term] appears in [text] flanked by non-alphanumerics. */
    private fun containsWord(text: String, term: String): Boolean {
        if (term.isEmpty()) return false
        var i = text.indexOf(term)
        while (i >= 0) {
            val before = if (i == 0) ' ' else text[i - 1]
            val end = i + term.length
            val after = if (end >= text.length) ' ' else text[end]
            if (!before.isLetterOrDigit() && !after.isLetterOrDigit()) return true
            i = text.indexOf(term, i + 1)
        }
        return false
    }
}
