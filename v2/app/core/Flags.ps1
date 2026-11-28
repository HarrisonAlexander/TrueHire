# Flags on Suggestions (ticket 04). Computed once, when a Suggestion is created (core\Generator.ps1), and saved on it as
# `flags`: [ { kind: 'duplicate', source: 'catalog'|'authored', category_id, category_name, match, score, reason }
#          | { kind: 'risky', topic, hit, reason } ]
# Flags warn and never block: a flagged Suggestion can still be edited, accepted or rejected.
# Both checks are deterministic and local: no AI call, no network.
#
# Near-duplicate: the Probe is compared with every Catalog Question and every Authored Question (any Category) by the
# overlap of their content words (stop words and interview framing such as "tell me about a time" dropped, light
# stemming), as a Dice coefficient. At or above $ThDuplicateThreshold it is flagged, naming the closest match.
#
# Risky topic: the Probe is searched for words about protected characteristics (age, family or marital status,
# pregnancy, health or disability, religion, nationality or national origin, race, sex or gender, sexual orientation).

$script:ThDuplicateThreshold = 0.6

$script:ThStopWords = @{}
foreach ($w in (-split @'
a an the and or but if then so of to in on at by for with from into onto about over under up down out off as
is are was were be been being am do does did done doing have has had having will would could should can may might must
i me my mine you your yours we us our he him his she her they them their it its this that these those there here
what when where which who whom why how not no yes than too very just also any some all each every more most such
tell describe give share walk talk example examples time times situation please something someone anything
'@)) { $script:ThStopWords[$w] = $true }

# Topic -> case-insensitive regex, matched on whole words and phrases. Order is the order flags are reported in.
# Words with a common everyday meaning (health, race, family, older, generation, visa, accent, male, temple, ill) only
# hit inside a phrase that asks about the person ("your health", "what race", "your family", "start a family"), so
# "the health of the codebase", "a race against the deadline" or "a family of products" stay clean.
$script:ThRiskyTopics = [ordered]@{
    'age'                            = '\b(how old|your age|what age|years? old|date of birth|birth ?(date|day|year)|when were you born|year (were )?you (were )?born|(plan|planning|going|intend|expect)(ing)? to retire|retirement (age|plans?)|(younger|older) than you|millennials?|baby boomers?)\b'
    'family or marital status'       = '\b(married|marriage|marital|spouses?|husbands?|wife|wives|divorced?|widow(ed|er)?|single (parent|mother|father|mum|mom|dad)|(your|my|their|his|her) famil(y|ies)|family (plans?|responsibilit(y|ies)|commitments?|obligations?|situation|status|life)|(start|starting|plan|planning|planned) (a|to start a) family|kids|children|child|childcare|daycare|babysit\w*|boyfriend|girlfriend|fianc\w*|in-laws?)\b'
    'pregnancy'                      = '\b(pregnan\w*|maternity|paternity|parental leave|expecting a baby|have (a baby|children|kids)|start(ing)? a family)\b'
    'health or disability'           = '\b((your|any|a|the candidate''s) health( (conditions?|issues?|problems?|history))?|health (conditions?|issues?|problems?|history)|mental (health|illness)|disabilit(y|ies)|disabled|handicap\w*|illness(es)?|sick (leave|days?|notes?)|sickness|medical (conditions?|history|leave|issues?|problems?)|medications?|diagnosed with|chronic (illness|pain|conditions?)|injur(y|ies|ed)|surgery|therapy|therapist|depression|anxiety (disorder|attacks?)|wheelchair|impairment)\b'
    'religion'                       = '\b(religio\w*|church(es)?|mosques?|synagogues?|place of worship|worship\w*|sabbath|holy days?|religious holidays?|(your|what) (faith|beliefs)|spiritual\w*|pray(s|ed|er|ers|ing)?)\b'
    'nationality or national origin' = '\b(nationality|national origin|citizenship|are you a citizen|immigra\w*|where (are|were) you (originally )?from|where were you born|originally from|native (country|language|tongue)|country of (origin|birth)|(your|foreign) accent|green card|work visa|visa status|first language|mother tongue)\b'
    'race'                           = '\b((your|what|which) race|race are you|racial\w*|ethnic\w*|skin colou?r|colou?r of (your|their) skin)\b'
    'sex or gender'                  = '\b(gender\w*|as a (woman|man)|being a (woman|man)|(your|what) sex|male or female|female or male)\b'
    'sexual orientation'             = '\b(sexual orientation|sexuality|gay|lesbian|bisexual|transgender|lgbt\w*)\b'
}

function Get-ThRiskyTopicFlags([string]$Probe) {
    <# A risky flag per protected topic the Probe touches: { kind: 'risky', topic, hit, reason }. #>
    $out = foreach ($topic in $script:ThRiskyTopics.Keys) {
        $m = [regex]::Match([string]$Probe, $script:ThRiskyTopics[$topic], 'IgnoreCase')
        if ($m.Success) {
            [ordered]@{ kind = 'risky'; topic = $topic; hit = $m.Value
                reason = "Touches $topic (`"$($m.Value)`"), a protected characteristic. Interview Questions must not ask about it." }
        }
    }
    , @($out)
}

function ConvertTo-ThContentWords([string]$Text) {
    <# The distinct content words of $Text: lowercased, punctuation and stop words removed, lightly stemmed. #>
    $set = [ordered]@{}
    foreach ($raw in [regex]::Split(([string]$Text).ToLowerInvariant(), "[^a-z0-9']+")) {
        $w = $raw.Trim("'")
        if ($w.EndsWith("'s")) { $w = $w.Substring(0, $w.Length - 2) }
        if ($w.Length -lt 2 -or $script:ThStopWords.ContainsKey($w)) { continue }
        if ($w.Length -gt 5 -and $w.EndsWith('ing')) { $w = $w.Substring(0, $w.Length - 3) }
        elseif ($w.Length -gt 4 -and $w.EndsWith('ed')) { $w = $w.Substring(0, $w.Length - 2) }
        elseif ($w.Length -gt 4 -and $w.EndsWith('ies')) { $w = $w.Substring(0, $w.Length - 3) + 'y' }
        elseif ($w.Length -gt 3 -and $w.EndsWith('s') -and -not $w.EndsWith('ss')) { $w = $w.Substring(0, $w.Length - 1) }
        if ($w.Length -gt 4 -and $w.EndsWith('e')) { $w = $w.Substring(0, $w.Length - 1) }
        $set[$w] = $true
    }
    , @($set.Keys)
}

function Get-ThProbeSimilarity([string]$A, [string]$B) {
    <# 0..1: Dice coefficient of the two texts' content words. 1 = the same words. #>
    $wa = ConvertTo-ThContentWords $A
    $wb = ConvertTo-ThContentWords $B
    if (-not $wa.Count -or -not $wb.Count) { return 0.0 }
    $setB = @{}; foreach ($w in $wb) { $setB[$w] = $true }
    $common = 0; foreach ($w in $wa) { if ($setB.ContainsKey($w)) { $common++ } }
    [double](2 * $common) / ($wa.Count + $wb.Count)
}

function Get-ThAuthoredComparisonQuestions {
    <# The Authored Questions as { category_id, category_name, probe }, via Read-ThAuthoredQuestions
       (core\AuthoredQuestions.ps1; format in docs\authored-questions.md). Flags only warn, so a missing or unreadable
       file, or entries without a probe, count as no Authored Questions rather than failing the generation. #>
    try { $all = Read-ThAuthoredQuestions } catch { return , @() }
    $out = foreach ($q in @($all)) {
        if (-not $q -or $q -is [string] -or $q -is [ValueType] -or -not $q.probe) { continue }
        [ordered]@{ category_id = [string]$q.category_id; category_name = [string]$q.category_name; probe = [string]$q.probe }
    }
    , @($out)
}

function Get-ThComparisonQuestions($Catalog) {
    <# Every Question a Suggestion is checked against: all Catalog Questions, then all Authored Questions, as
       { source: 'catalog'|'authored', category_id, category_name, probe }. -Catalog: an already-read Catalog
       (Read-ThCatalog), so a request reads it once; read here when not given. #>
    $out = [Collections.Generic.List[object]]::new()
    $names = @{}
    $cat = $Catalog
    if (-not $cat) { try { $cat = Read-ThCatalog } catch { $cat = $null } }
    if ($cat) {
        foreach ($c in @($cat.categories)) {
            $name = if ($c.displayName) { [string]$c.displayName } else { [string]$c.name }
            $names[[string]$c.id] = $name
            foreach ($q in @($c.questions)) {
                if ($q.probe) { $out.Add([ordered]@{ source = 'catalog'; category_id = [string]$c.id; category_name = $name; probe = [string]$q.probe }) }
            }
        }
    }
    foreach ($q in (Get-ThAuthoredComparisonQuestions)) {
        $name = if ($names.ContainsKey($q.category_id)) { $names[$q.category_id] } elseif ($q.category_name) { $q.category_name } else { $q.category_id }
        $out.Add([ordered]@{ source = 'authored'; category_id = $q.category_id; category_name = $name; probe = $q.probe })
    }
    , @($out)
}

function Get-ThSuggestionFlags {
    <# The flags for one Probe (see the top of this file). -Comparison defaults to Get-ThComparisonQuestions; pass it
       when flagging several Suggestions so the files are read once. #>
    param([AllowEmptyString()][string]$Probe, $Comparison)
    if ($null -eq $Comparison) { $Comparison = Get-ThComparisonQuestions }
    $flags = [Collections.Generic.List[object]]::new()
    $best = $null; $bestScore = 0.0
    foreach ($q in @($Comparison)) {
        if (-not $q) { continue }
        $s = Get-ThProbeSimilarity $Probe $q.probe
        if ($s -gt $bestScore) { $best = $q; $bestScore = $s }
    }
    if ($best -and $bestScore -ge $script:ThDuplicateThreshold) {
        $where = if ($best.source -eq 'authored') { 'one of your Authored Questions' } else { 'a Catalog Question' }
        $flags.Add([ordered]@{ kind = 'duplicate'; source = $best.source; category_id = $best.category_id
                category_name = $best.category_name; match = $best.probe; score = [Math]::Round($bestScore, 2)
                reason = "Close to $where ($($best.category_name)): `"$($best.probe)`"" })
    }
    foreach ($f in (Get-ThRiskyTopicFlags $Probe)) { $flags.Add($f) }
    , @($flags)
}
