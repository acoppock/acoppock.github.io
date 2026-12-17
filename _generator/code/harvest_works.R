# Layer 2 of the new site: read the paper folders, join the bibliography, and
# return tidy tables. Pure. Reads, writes nothing.
#
# The bib owns author/title/journal/year/volume/number/pages/DOI; paper.yaml
# owns links, kind, stage, assets, rights and never restates a bib field. The
# join is bibtex_key.

library(tidyverse)
library(glue)
library(yaml)
library(readxl)

source("site/code/read_bib.R")

# Paper folders live under original_materials/ (Alex, 2026-07-30), which keeps
# the 70 of them out of the type-based directories at the top of works/ and
# matches the original_materials/<work_id>/ convention the meta-analysis
# projects already use.
works_dir <- function(root = ".") file.path(root, "catalog")

harvest_works <- function(root = ".") {
  work_dirs <- list.dirs(works_dir(root), recursive = FALSE) |>
    keep(~ file.exists(file.path(.x, "metadata", "work.yaml")))

  meta <- work_dirs |>
    set_names(basename) |>
    map(~ read_yaml(file.path(.x, "metadata", "work.yaml")))

  works_tbl <- imap(meta, function(m, id) {
    tibble(
      work_id = id,
      bibtex_key = m$bibtex_key %||% NA_character_,
      kind = m$kind %||% NA_character_,
      stage = m$stage %||% NA_character_,
      # Software only: `cran` or `github`, which splits the Software listing
      # (Alex, 2026-10-26). Hand-owned; check_package_versions() reports a
      # package whose CRAN status has moved out from under it.
      distribution = m$distribution %||% NA_character_,
      # Four hand-written labels, all optional, all migrated out of
      # projects_by_hand.xlsx on 2026-08-01. Consumers fall back to something
      # built from the bib, so a new work needs none of them to appear.
      #   short_title  "Digital Demobilization: Aggarwal et al. (2023, NHB)"
      #   nickname     "Differential mobilization"
      #   plot_label   the same, hand-wrapped over lines, for a figure
      #   slug         a short mnemonic id, not the work_id
      short_title = m$short_title %||% NA_character_,
      nickname = m$nickname %||% NA_character_,
      plot_label = m$plot_label %||% NA_character_,
      slug = m$slug %||% NA_character_,
      topics = list(as.character(unlist(m$topics %||% character()))),
      rights = m$rights %||% NA_character_,
      active_maintenance = m$active_maintenance$status %||% NA_character_,
      maintenance_repo = m$active_maintenance$repo %||% NA_character_,
      has_custom = file.exists(file.path(works_dir(root), id, "metadata", "custom.md"))
    )
  }) |>
    list_rbind()

  # Named slots and the labelled extras land in one table, distinguished by
  # `slot`, so a page template iterates once and check_works() tests once.
  named_slots <- c("paper", "appendix", "journal", "replication_archive", "project", "design")

  links <- imap(meta, function(m, id) {
    named <- named_slots |>
      map(function(s) {
        v <- m$links[[s]]
        if (is.null(v)) return(NULL)
        tibble(work_id = id, slot = s, label = NA_character_, target = as.character(v))
      }) |>
      list_rbind()

    paps <- m$links$preanalysis_plans %||% list()
    pap_rows <- if (length(paps)) {
      tibble(work_id = id, slot = "preanalysis_plan", label = NA_character_,
             target = as.character(unlist(paps)))
    } else NULL

    extras <- m$links$extra %||% list()
    extra_rows <- if (length(extras)) {
      map(extras, ~ tibble(
        work_id = id, slot = "extra",
        label = .x$label %||% NA_character_,
        target = as.character(.x$url %||% .x$file)
      )) |> list_rbind()
    } else NULL

    bind_rows(named, pap_rows, extra_rows)
  }) |>
    list_rbind() |>
    mutate(is_url = str_starts(target, "http"))

  # A work that folds another into it. The superseded id keeps its published
  # URL through a stub page rather than 404ing, which is how a merge respects
  # the URL policy.
  supersedes <- imap(meta, function(m, id) {
    ids <- m$supersedes %||% list()
    if (!length(ids)) return(NULL)
    tibble(work_id = id, superseded = as.character(unlist(ids)))
  }) |>
    list_rbind()

  # Files that must exist at the published root even though NO page links them.
  # Found in Phase 3: 15 preprint and alternate-appendix PDFs are live, citable,
  # and linked from nowhere, so a generated build would have dropped them. They
  # are exactly the un-redirectable PDFs the URL policy exists to protect.
  published_files <- imap(meta, function(m, id) {
    files <- m$published_files %||% list()
    if (!length(files)) return(NULL)
    tibble(work_id = id, file = as.character(unlist(files)))
  }) |>
    list_rbind()

  # DERIVED, not stored (2026-07-30). Coauthors are the bib's author list
  # intersected with the people who have a website on file, so recording them in
  # paper.yaml stored the bib's own facts a second time. The migration wrote
  # `coauthors: []` for all 67 works and silently dropped ~60 coauthor links
  # from the pages, which is what storing a derivable fact buys you.
  coauthor_file <- read_excel(file.path(root, "data", "coauthors_by_hand.xlsx"))
  bib_early <- read_bib(file.path(root, "bibliography", "bibliography.bib"))

  # Matched on first initial plus surname rather than on the exact string. The
  # bib and the coauthors file disagree on punctuation and middle initials
  # ("Matthew H Graham" against "Matthew H. Graham", "Ben M. Tappin" against
  # "Ben Tappin"), and an exact join drops those links silently.
  name_key <- function(x) {
    x |>
      stri_trans_general("Latin-ASCII") |>
      str_replace_all("[^A-Za-z ]", " ") |>
      str_squish() |>
      str_to_lower() |>
      (\(s) str_c(str_sub(s, 1, 1), "_", word(s, -1)))()
  }

  coauthors <- works_tbl |>
    select(work_id, bibtex_key) |>
    left_join(bib_early |> select(bibtex_key, author_parsed), by = "bibtex_key") |>
    mutate(people = map(author_parsed, ~ if (is.null(.x)) character() else .x$full_name)) |>
    select(work_id, people) |>
    unnest(people) |>
    mutate(k = name_key(people)) |>
    inner_join(coauthor_file |> select(slug, full_name) |> mutate(k = name_key(full_name)),
               by = "k") |>
    select(work_id, slug, bib_name = people)

  assets <- imap(meta, function(m, id) {
    roles <- names(m$assets %||% list())
    roles |>
      map(function(r) {
        a <- m$assets[[r]]
        if (is.null(a)) return(NULL)
        tibble(
          work_id = id, role = r,
          file = a$file %||% NA_character_,
          recipe = a$recipe %||% NA_character_,
          source = a$source %||% NA_character_,
          gloss = a$gloss %||% NA_character_,
          figure_label = a$figure_label %||% NA_character_,
          # Where the figure came from, when it was not the paper. One display
          # figure is from an AJPS blog post rather than the article.
          figure_source = a$figure_source %||% NA_character_,
          caption = a$caption %||% NA_character_
        )
      }) |>
      list_rbind()
  }) |>
    list_rbind()

  # read_bib() rather than bib2df: it matches braces instead of guessing at line
  # endings, so an entry's final field survives; it converts LaTeX accents to
  # UTF-8; and it splits names by BibTeX's rules. See notes/port_audit_20260730.md
  # for the four workarounds it retires.
  bib <- bib_early

  list(works = works_tbl, links = links, coauthors = coauthors, assets = assets,
       supersedes = supersedes,
       published_files = published_files, bib = bib)
}

# Every check returns rows rather than stopping, so one run reports everything
# wrong instead of the first thing wrong.
# Abstract typography ----
#
# An abstract reaches metadata/abstract.txt by being copied out of a PDF, a
# publisher's HTML or a LaTeX source, and each of those leaves its own residue.
# As of 2026-09-11 the 61 abstracts in the catalog carried raw JATS markup on
# one page, LaTeX quotation marks on four, two words broken at a PDF line end,
# a doubled space, a dropped letter ("used to easure discrimination") and a
# missing space ("individuals holdpolitical views"). None of it had ever been
# seen, because the only check on an abstract was whether the file exists.
#
# Two shapes look like defects and are not, so both are excluded by the pattern
# rather than carried as exceptions: a suspended hyphen ("moderate- and
# low-information") is not a line break, and a currency sign is not a LaTeX
# dollar, so the LaTeX rule wants a control sequence rather than a bare $.
abstract_marks <- tribble(
  ~check,             ~pattern,                                     ~detail,
  "abstract markup",  "</?[A-Za-z][^>]*>",                          "HTML or JATS markup",
  "abstract markup",  "&[A-Za-z]+;|&#[0-9]+;",                      "an HTML entity",
  "abstract latex",   "\\\\[A-Za-z]+",                              "a LaTeX control sequence",
  "abstract latex",   "``|''",                                      "LaTeX quotation marks",
  "abstract latex",   "[{}]",                                       "a brace",
  "abstract glyph",   "[ﬀ-ﬆ]",                            "a ligature codepoint",
  "abstract glyph",   "[­​-‍⁠﻿]",          "an invisible character",
  "abstract glyph",   "[   ]",                       "a non-breaking space",
  "abstract spacing", "\t",                                         "a tab",
  "abstract spacing", "\\S  +\\S",                                  "a doubled space",
  "abstract spacing", "[a-z]{2,}- (?!and |or |to |nor |but )[a-z]", "a word broken at a line end"
)

DICTIONARY <- "/usr/share/dict/words"

abstract_tokens <- function(text) {
  text |>
    str_replace_all("’", "'") |>
    str_remove_all("'s\\b") |>
    str_remove_all("'") |>
    str_extract_all("[A-Za-z][A-Za-z-]*") |>
    unlist() |>
    # A suspended hyphen is punctuation, not part of the word: "moderate- and
    # low-information" gives the token "moderate", which is an ordinary word.
    str_remove("-+$")
}

# The dictionary has no inflections, so a handful of endings are stripped
# before the lookup. Without them "conducted", "studies" and "properties" are
# all unknown words and the check reports 400 of them.
in_dictionary <- function(word, words) {
  stems <- c(word,
             str_remove(word, "s$"), str_remove(word, "es$"),
             # Both stems of a past tense: "analyzed" wants "analyze" and
             # "conducted" wants "conduct", and dropping only "ed" reported
             # every regular participle in the catalog as an unknown word.
             str_remove(word, "d$"), str_remove(word, "ed$"),
             str_remove(word, "ing$"), str_c(str_remove(word, "ing$"), "e"),
             str_remove(word, "ly$"), str_remove(word, "er$"),
             str_remove(word, "est$"), str_c(str_remove(word, "ies$"), "y"))
  # A suspended hyphen leaves an empty part ("moderate-" from "moderate- and
  # low-information"), and an empty string is in no dictionary.
  parts <- str_split_1(word, "-")
  any(stems %in% words) ||
    (length(parts) > 1 && all(map_lgl(parts, in_dictionary, words = words)))
}

check_abstracts <- function(root = ".") {
  abstracts <- tibble(path = list.files(works_dir(root), pattern = "^abstract[.]txt$",
                                        recursive = TRUE, full.names = TRUE)) |>
    mutate(work_id = basename(dirname(dirname(path))),
           text = map_chr(path, read_file))

  marks <- expand_grid(abstracts, abstract_marks) |>
    mutate(found = str_extract(text, pattern)) |>
    filter(!is.na(found)) |>
    transmute(work_id, severity = "error", check,
              detail = str_c(detail, ": ", str_squish(found)))

  # A combining accent is a defect only where the letter HAS a precomposed
  # form, which is the one a copy-paste out of a PDF loses. The D-circumflex in
  # aggarwal_etal_2023's abstract has none, so it is the authors' own notation
  # rather than residue, and comparing against NFC tells the two apart without
  # an exception list.
  decomposed <- abstracts |>
    filter(stringi::stri_trans_nfc(text) != text) |>
    transmute(work_id, severity = "error", check = "abstract glyph",
              detail = "a letter is written as a base plus a combining accent")

  # A dropped letter passes every pattern above, so the second tier is a word
  # list: a token in no dictionary that appears in no other abstract either.
  # Jargon and package names are hapaxes too, which is what
  # data/abstract_words_by_hand.txt holds. Reported rather than fatal, because
  # the judgment is a human's.
  accepted <- read_lines(file.path(root, "data", "abstract_words_by_hand.txt")) |>
    str_subset("^#", negate = TRUE) |>
    str_subset("\\S")
  if (!file.exists(DICTIONARY)) {
    # Said out loud rather than skipped: a check that silently measures nothing
    # reads exactly like a check that passed.
    wording <- tibble(work_id = NA_character_, severity = "report",
                      check = "abstract wording",
                      detail = str_c("not run: no word list at ", DICTIONARY))
  } else {
    words <- str_to_lower(read_lines(DICTIONARY))
    wording <- abstracts |>
      transmute(work_id, word = map(text, abstract_tokens)) |>
      unnest(word) |>
      filter(!str_detect(word, "^[A-Z]")) |>
      mutate(word = str_to_lower(word)) |>
      add_count(word, name = "in_catalog") |>
      # The dictionary test comes last and on its own, because filter() runs
      # each expression over the whole column rather than short-circuiting:
      # testing every token took a minute and a half, and testing only the
      # words that survive the two cheap filters takes no measurable time.
      filter(in_catalog == 1, !word %in% accepted) |>
      filter(!map_lgl(word, in_dictionary, words = words)) |>
      transmute(work_id, severity = "report", check = "abstract wording",
                detail = str_c("'", word,
                               "' is in no dictionary and in no other abstract"))
  }

  bind_rows(marks, decomposed, wording)
}


check_works <- function(harvest, root = ".") {
  issue <- function(work_id, severity, check, detail) {
    tibble(work_id = work_id, severity = severity, check = check, detail = detail)
  }

  works_tbl <- harvest$works
  bib_keys <- harvest$bib$bibtex_key

  # A work with no bib entry is LEGAL while it is unpublished (2026-08-03): a
  # project exists before its paper does, and the timelines want it from the
  # day it has a submission row. `bibtex_key: ~` says so explicitly. It stays
  # FATAL for anything that renders a page, because a page with no bib entry
  # has no citation, no title and no venue.
  renders_page <- works_tbl$stage %in% c("published", "working") & works_tbl$kind != "software"

  missing_bib <- works_tbl |>
    mutate(renders_page = renders_page) |>
    filter(is.na(bibtex_key) | !bibtex_key %in% bib_keys) |>
    transmute(
      work_id,
      severity = if_else(renders_page, "error", "report"),
      check = "bib join",
      detail = if_else(
        renders_page,
        str_c("no bib entry for '", coalesce(bibtex_key, work_id),
              "', and this work renders a page"),
        str_c("no bib entry yet; legal while ", stage,
              ". Add one when the paper exists.")
      )
    )

  # A bib entry with no folder is LEGAL (Alex, 2026-07-30): the bib's scope is
  # set by its consumer, the CV, not by authorship, so it holds reviews of
  # Alex's work and anything else the CV cites. Reported for triage, never fatal.
  orphan_bib <- tibble(bibtex_key = setdiff(bib_keys, works_tbl$bibtex_key)) |>
    transmute(work_id = bibtex_key, severity = "report", check = "bib entry with no folder",
              detail = "legal: bib scope is the CV's needs. Triage by hand.")

  # `kind` is the SITE GROUPING, not the publication type: the bib already owns
  # the latter as `entry_type`. That is why `review` and `crowdsourced` are
  # kinds even though both are @article, and why coppock_2020 is `article`
  # despite being @incollection, since the site lists it under Articles.
  # review / crowdsourced / dissertation were added 2026-07-30 during Phase 3,
  # when the migration met the five sections the live site actually has.
  bad_kind <- works_tbl |>
    filter(!kind %in% c("article", "book", "chapter", "software", "note",
                        "review", "crowdsourced", "dissertation")) |>
    transmute(work_id, severity = "error", check = "kind", detail = str_c("unknown kind '", kind, "'"))

  bad_stage <- works_tbl |>
    filter(!stage %in% c("published", "working", "staged", "dormant")) |>
    transmute(work_id, severity = "error", check = "stage", detail = str_c("unknown stage '", stage, "'"))

  bad_distribution <- works_tbl |>
    filter(kind == "software", !distribution %in% c("cran", "github")) |>
    transmute(work_id, severity = "error", check = "distribution",
              detail = str_c("software needs distribution: cran or github, not '", distribution, "'"))

  # A work's files live in its own folder. The flat directories remain as a
  # fallback for what has not moved (site content with no work, such as the
  # syllabi and the notes PDFs), so this resolves during and after the
  # migration rather than only after it.
  find_file <- function(f, id = NULL) {
    if (is.na(f)) return(NA_character_)
    own <- if (!is.null(id)) {
      file.path(works_dir(root), id, c("original_materials", "assets", "metadata"), f)
    } else character()
    flat <- file.path(root, c("documents", "display_figures", "card_figures",
                              "book_covers", "site/images"), f)
    hit <- c(own, flat)[file.exists(c(own, flat))]
    if (length(hit)) hit[1] else NA_character_
  }

  asset_files <- harvest$assets |>
    filter(!is.na(file)) |>
    mutate(found = map2_chr(file, work_id, find_file)) |>
    filter(is.na(found)) |>
    transmute(work_id, severity = "error", check = "asset file",
              detail = str_c(role, ": '", file, "' not found on disk"))

  link_files <- harvest$links |>
    filter(!is_url) |>
    mutate(found = map2_chr(target, work_id, find_file)) |>
    filter(is.na(found)) |>
    transmute(work_id, severity = "error", check = "link target",
              detail = str_c(slot, ": '", target, "' not found on disk"))

  published_missing <- harvest$published_files |>
    mutate(found = map2_chr(file, work_id, find_file)) |>
    filter(is.na(found)) |>
    transmute(work_id, severity = "error", check = "published file",
              detail = str_c("'", file, "' is recorded as published but is not on disk"))

  coauthor_file <- read_excel(file.path(root, "data", "coauthors_by_hand.xlsx"))
  # A book's FULL PDF is never published. For `kind: book`, `<work_id>.pdf` is
  # the whole book: coppock_2022.pdf is Persuasion in Parallel and
  # blair_coppock_humphreys_2023.pdf is the reconstructed PUP first printing.
  # Both are held in the catalog on purpose, as ground truth for their errata
  # audits, and neither may reach the site.
  #
  # This is what `paper: null  # a book has no paper PDF` on coppock_2022 was
  # doing on its own, and a comment does not survive an edit. On 2026-08-27
  # blair_coppock_humphreys_2023's `paper:` was repointed from
  # book.declaredesign.org to the local 40MB PDF, and the next build copied the
  # whole book to the site root and pointed the home page at it. It was caught
  # in `git status` before the commit, which is luck rather than a process.
  #
  # The precedent this prevents repeating is the 2026-07-30 leak of the
  # watermarked Persuasion in Parallel: publicly retrievable, linked from
  # nothing, and STILL reachable at an old commit SHA today, because purging it
  # from the history needs a request to GitHub Support that only Alex can file.
  # Publishing a book is not something this repo can fully undo, so the check
  # belongs before publication rather than after.
  #
  # A book page publishes its cover, errata, sample chapters and press link, so
  # the rule costs nothing a book page wants. To publish part of a book, name
  # the file something other than `<work_id>.pdf`, which is what
  # persuasion_in_parallel_chapter_1.pdf already does.
  book_ids <- works_tbl |> filter(kind == "book") |> pull(work_id)
  full_book <- set_names(str_c(book_ids, ".pdf"), book_ids)

  linked_book <- harvest$links |>
    filter(!is_url, work_id %in% book_ids, target == full_book[work_id]) |>
    transmute(work_id, severity = "error", check = "book pdf",
              detail = str_c(slot, ": '", target,
                             "' is the full book and must never be published"))

  published_book <- harvest$published_files |>
    filter(work_id %in% book_ids, file == full_book[work_id]) |>
    transmute(work_id, severity = "error", check = "book pdf",
              detail = str_c("'", file,
                             "' is the full book and must never be published"))

  bad_coauthors <- harvest$coauthors |>
    filter(!slug %in% coauthor_file$slug) |>
    transmute(work_id, severity = "error", check = "coauthor slug",
              detail = str_c("'", slug, "' is not in coauthors_by_hand.xlsx"))

  # A display asset with no gloss is the thing vn_20 asked for and no current
  # page has. Reported, not fatal, because the glosses are written by hand.
  missing_gloss <- harvest$assets |>
    filter(role == "display", !is.na(file), is.na(gloss)) |>
    transmute(work_id, severity = "report", check = "gloss",
              detail = "display asset has no gloss")

  # Dormant works are excluded: nothing renders them, so there is no page for
  # an abstract to be missing from, and reporting one every run trains the eye
  # to skip the report.
  missing_abstract <- works_tbl |>
    filter(kind %in% c("article", "book", "chapter"), stage != "dormant") |>
    mutate(path = file.path(works_dir(root), work_id, "metadata", "abstract.txt")) |>
    filter(!file.exists(path)) |>
    transmute(work_id, severity = "report", check = "abstract",
              detail = "no metadata/abstract.txt")

  bind_rows(missing_bib, bad_kind, bad_stage, bad_distribution, asset_files, link_files, published_missing,
            linked_book, published_book,
            bad_coauthors, missing_gloss, missing_abstract, check_abstracts(root),
            orphan_bib) |>
    arrange(factor(severity, levels = c("error", "report")), work_id)
}

# Social preview tags. Quarto's own `open-graph` option belongs to the website
# project type and this project is `type: default`, so the tags are emitted per
# page instead. `header-includes` rather than `include-in-header`, because the
# latter is already set at project level and a document-level value would
# replace it rather than add to it.
#
# Without these, a link to any page posted on Bluesky or Slack rendered as a
# bare URL: no title, no description, no image, though all three were already
# generated for every work.
SITE_URL <- "https://alexandercoppock.com"

og_escape <- function(x) {
  x |>
    str_replace_all("&", "&amp;") |>
    str_replace_all('"', "&quot;") |>
    str_replace_all("<", "&lt;") |>
    str_replace_all(">", "&gt;") |>
    str_squish()
}

og_front_matter <- function(page_title, description, image, url, type = "website",
                            extra = NULL, canonical = url) {
  # Platforms cut descriptions around 200 characters; cutting on a word here
  # means the preview ends on a word rather than mid-syllable.
  desc <- og_escape(description)
  if (str_length(desc) > 200) {
    desc <- str_c(str_trim(str_sub(desc, 1, 197) |> str_remove("\\S*$")), "...")
  }
  tags <- c(
    str_c('<meta property="og:type" content="', type, '">'),
    str_c('<meta property="og:title" content="', og_escape(page_title), '">'),
    str_c('<meta property="og:description" content="', desc, '">'),
    str_c('<meta property="og:url" content="', SITE_URL, "/", url, '">'),
    str_c('<meta property="og:site_name" content="Alexander Coppock">'),
    str_c('<meta property="og:image" content="', SITE_URL, "/", image, '">'),
    '<meta name="twitter:card" content="summary">',
    str_c('<meta name="description" content="', desc, '">')
  )
  # Search Console flagged "Duplicate without user-selected canonical" because
  # / and /index.html both serve the homepage and no page named its own URL
  # (2026-12-17). Every page names one; a moved-page stub names the page that
  # replaced it; the 404 page passes NA and names none.
  if (!is.na(canonical)) {
    tags <- c(tags, str_c('<link rel="canonical" href="', SITE_URL, "/", canonical, '">'))
  }
  # Machine-readable metadata for indexers and agents (Alex, 2026-12-14): the
  # Highwire citation_* tags Google Scholar reads, and JSON-LD. NOT fenced as
  # ```{=html}: Quarto silently drops a raw fence inside header-includes, and
  # every tag in it vanished from the page. Bare lines pass through as raw
  # HTML, and pandoc keeps a <script> body verbatim, so the JSON survives.
  tags <- c(tags, extra)
  str_c('header-includes: |\n', str_flatten(str_c("  ", tags), "\n"), "\n")
}

# Structured data ----

# Alex as a schema.org Person. The homepage carries the full record; every
# paper names him by the same @id, which is what lets an indexer join the
# papers to one author rather than to several people who share a name.
# `sameAs` holds only identifiers verified to be his: ORCID from his own
# correspondence, GitHub from this repository's remote, Bluesky from the site,
# and the Scholar and Northwestern profiles from Alex (2026-12-15).
SITE_PERSON_ID <- str_c(SITE_URL, "/#person")

site_person <- list(
  "@type" = "Person",
  "@id" = SITE_PERSON_ID,
  name = "Alexander Coppock",
  url = str_c(SITE_URL, "/"),
  jobTitle = "Associate Professor of Political Science",
  affiliation = list("@type" = "CollegeOrUniversity", name = "Northwestern University",
                     url = "https://www.northwestern.edu/"),
  sameAs = c("https://orcid.org/0000-0002-5733-2386",
             "https://github.com/acoppock",
             "https://bsky.app/profile/aecoppock.bsky.social",
             "https://scholar.google.com/citations?user=4LJmDWkAAAAJ",
             "https://polisci.northwestern.edu/people/core-faculty/alex-coppock.html")
)

# `</` is escaped so that a title or abstract containing "</script>" cannot
# close the block early.
json_ld <- function(x) {
  json <- jsonlite::toJSON(c(list("@context" = "https://schema.org"), x),
                           auto_unbox = TRUE) |>
    as.character() |>
    str_replace_all(fixed("</"), "<\\/")
  str_c('<script type="application/ld+json">', json, "</script>")
}
