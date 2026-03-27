suppressPackageStartupMessages({
  library(stringr)
  library(dplyr)
  library(jsonlite)
  library(httr)
})


# 0) Helper functions

`%||%` <- function(x, y) if (is.null(x)) y else x


ensure_dir <- function(path) {
  dir.create(path, recursive = TRUE, showWarnings = FALSE)
  normalizePath(path, winslash = "/", mustWork = FALSE)
}

safe_text <- function(x) {
  if (is.null(x) || length(x) == 0 || is.na(x)) return("")
  x <- enc2utf8(x)
  x <- iconv(x, from = "", to = "UTF-8", sub = "")
  x
}

clean_model_output <- function(txt) {
  # output LLM processing for json extraction
  txt <- gsub("\b", "", txt, fixed = TRUE)
  txt <- gsub("\r", "", txt, fixed = TRUE)
  txt <- gsub("\u001b\\[[0-9;]*[A-Za-z]", "", txt, perl = TRUE)
  txt
}

predict_for_batch <- function(n_items) {
  # dynamic limit for output tokens
  
  min(as.integer(2000L + 3000L * n_items), 12000L)
}

# ---------------------------------


# 1) Preprocessing

# abstract.txt -> table of papers
preprocessing <- function(abstracts_path) {
  if (!file.exists(abstracts_path)) stop("abstracts file not found: ", abstracts_path)
  
  lines <- readLines(abstracts_path, warn = FALSE, encoding = "UTF-8")
  lines <- iconv(lines, from = "", to = "UTF-8", sub = "")
  text <- paste(lines, collapse = "\n")
  
  entries <- str_split(str_trim(text), "\\n\\s*\\n\\s*\\n+", simplify = FALSE)[[1]]
  entries <- str_trim(entries)
  entries <- entries[nzchar(entries)]
  
  # one abstract -> infos
  parse_entry <- function(entry) {
    
    rec_num  <- str_match(entry, "Record Number:\\s*(\\d+)")[, 2]
    doi      <- str_match(entry, "DOI:\\s*([^\\r\\n]+)")[, 2]
    author   <- str_match(entry, "Author:\\s*([^\\r\\n]+)")[, 2]
    year     <- str_match(entry, "Year:\\s*(\\d{4})")[, 2]
    title    <- str_match(entry, "Title:\\s*([^\\r\\n]+)")[, 2]
    abstract <- str_match(entry, "(?s)Abstract:\\s*(.*?)(?=\\n\\s*\\n|\\nURL\\b|$)")[, 2]
    
    if (any(is.na(c(rec_num, title, abstract)))) return(NULL)
    
    doi <- ifelse(is.na(doi), "", doi)
    first_author <- ifelse(is.na(author), "", str_trim(str_split(author, ",", simplify = TRUE)[1]))
    
    title_clean <- safe_text(str_trim(title))
    abstract_clean <- safe_text(str_trim(abstract))
    abstract_clean <- gsub("\\s+", " ", abstract_clean, perl = TRUE)
    
    data.frame(
      RecordNumber = safe_text(str_trim(rec_num)),
      DOI          = safe_text(str_trim(doi)),
      FirstAuthor  = safe_text(first_author),
      Year         = safe_text(year),
      Title        = title_clean,
      Abstract     = abstract_clean,
      stringsAsFactors = FALSE
    )
  }
  
  df <- bind_rows(lapply(entries, parse_entry))
  
  if (nrow(df) == 0) stop("No valid records parsed from abstracts file.")
  
  # empty fields to complete
  df %>%
    mutate(
      causal_question_answer          = NA_character_,
      causal_question_evidence        = NA_character_,
      causal_question_justification   = NA_character_,
      medical_question_answer         = NA_character_,
      medical_question_evidence       = NA_character_,
      medical_question_justification  = NA_character_,
      effect_estimate_answer          = NA_character_,
      effect_estimate_evidence        = NA_character_,
      effect_estimate_justification   = NA_character_,
      data_source_answer              = NA_character_,
      data_source_evidence            = NA_character_,
      data_source_justification       = NA_character_,
      screening_decision              = NA_character_
    )
}

# ---------------------------------



# 2) Prompt

# row in table of papers -> clean abstract to be processed
format_abstract <- function(row) {
  paste0(
    "---\n",
    "RecordNumber: ", row[["RecordNumber"]], "\n",
    "DOI: ", row[["DOI"]], "\n",
    "Title: ", row[["Title"]], "\n",
    "Abstract: ", row[["Abstract"]], "\n"
  )
}

# join k abstracts into one prompt block
build_batch_text <- function(subset_df) {
  paste(
    vapply(
      seq_len(nrow(subset_df)),
      function(j) format_abstract(subset_df[j, , drop = FALSE]),
      character(1)
    ),
    collapse = "\n\n"
  )
}

# --------------------------------




# 3) JSON extraction
# manual bracket parser
# finds first complete JSON array even if model prints extra text
# needed because LLM sometimes adds comments / explanations

extract_json_array_robust <- function(txt) {
  txt <- clean_model_output(txt)
  if (!nzchar(txt)) return(NA_character_)
  chars <- strsplit(txt, "", fixed = TRUE)[[1]]
  
  in_string <- FALSE
  escaped <- FALSE
  depth <- 0L
  start <- NA_integer_
  
  for (i in seq_along(chars)) {
    ch <- chars[i]
    
    if (escaped) {
      escaped <- FALSE
      next
    }
    
    if (in_string && ch == "\\") {
      escaped <- TRUE
      next
    }
    
    if (ch == "\"") {
      in_string <- !in_string
      next
    }
    
    if (in_string) next
    
    if (ch == "[") {
      if (depth == 0L) start <- i
      depth <- depth + 1L
      next
    }
    
    if (ch == "]" && depth > 0L) {
      depth <- depth - 1L
      if (depth == 0L && !is.na(start)) {
        json_candidate <- paste(chars[start:i], collapse = "")
        return(json_candidate)
      }
    }
  }
  
  NA_character_
}

# ------------------------------------




# 4) OpenAI API call

# uses KEY from environment
# prompt consists in instructions and a batch of abstracts
# send prompt to gpt API and return the answer

call_gpt <- function(prompt,
                           run_dir,
                           batch_id,
                           model = model,
                           # Key from environment
                           api_key = Sys.getenv("OPENAI_API_KEY"),
                           temp = 0,
                           seed = 42,
                           n_predict = 2000,
                           max_retries = 5) {
  
  
  # file managing
  logs_dir   <- ensure_dir(file.path(run_dir, "logs"))
  errors_dir <- ensure_dir(file.path(run_dir, "errors"))
  faulty_dir <- ensure_dir(file.path(run_dir, "faulty_json"))
  
  tag <- sprintf("b%03d", batch_id)
  
  promptfile <- file.path(logs_dir,   paste0(tag, "_prompt.txt"))
  stdoutfile <- file.path(logs_dir,   paste0(tag, "_stdout.txt"))
  errfile    <- file.path(errors_dir, paste0(tag, "_stderr.log"))
  failfile   <- file.path(errors_dir, paste0(tag, "_fail.log"))
  badjson    <- file.path(faulty_dir, paste0(tag, "_faulty.txt"))
  
  if (!nzchar(api_key)) {
    writeLines("OPENAI_API_KEY not set", failfile, useBytes = TRUE)
    return(NULL)
  }
  
  # Extra rule for LLM
  prompt2 <- paste0(
    prompt,
    "\n\nReturn exactly one JSON array and nothing else."
  )
  
  writeLines(prompt2, promptfile, useBytes = TRUE)
  
  # prepare promt
  body <- list(
    model = model,
    messages = list(
      list(
        role = "system",
        content = "You are a careful screening assistant. Return exactly one valid JSON array and nothing else."
      ),
      list(
        role = "user",
        content = prompt2
      )
    ),
    #temperature = temp,
    max_completion_tokens = as.integer(n_predict),
    seed = as.integer(seed)
  )
  
  res <- NULL
  last_error_text <- NULL
  
  # request to OpenAI
  for (attempt in seq_len(max_retries)) {
    res <- tryCatch(
      httr::POST(
        url = "https://api.openai.com/v1/chat/completions",
        httr::add_headers(
          Authorization = paste("Bearer", api_key),
          `Content-Type` = "application/json"
        ),
        body = jsonlite::toJSON(body, auto_unbox = TRUE, null = "null"),
        encode = "raw",
        httr::timeout(600)
      ),
      error = function(e) {
        last_error_text <<- conditionMessage(e)
        return(NULL)
      }
    )
    
    if (is.null(res)) {
      if (attempt < max_retries) Sys.sleep(min(2^(attempt - 1), 30))
      next
    }
    
    status <- httr::status_code(res)
    raw_txt <- httr::content(res, as = "text", encoding = "UTF-8")
    writeLines(raw_txt, stdoutfile, useBytes = TRUE)
    
    if (status >= 200 && status < 300) {
      parsed_outer <- tryCatch(
        jsonlite::fromJSON(raw_txt, simplifyVector = FALSE),
        error = function(e) NULL
      )
      
      if (is.null(parsed_outer)) {
        writeLines(raw_txt, badjson, useBytes = TRUE)
        warning(sprintf("Batch %d: API response could not be parsed.", batch_id), call. = FALSE)
        return(NULL)
      }
      
      out_txt <- parsed_outer$choices[[1]]$message$content %||% ""
      
      txt_clean <- clean_model_output(out_txt)
      json_str <- extract_json_array_robust(txt_clean)
      
      if (is.na(json_str)) {
        writeLines(txt_clean, badjson, useBytes = TRUE)
        warning(sprintf("Batch %d: no JSON found.", batch_id), call. = FALSE)
        return(NULL)
      }
      
      parsed <- tryCatch(
        jsonlite::fromJSON(json_str, simplifyVector = FALSE),
        error = function(e) {
          writeLines(json_str, badjson, useBytes = TRUE)
          warning(sprintf("Batch %d: JSON parse failed: %s", batch_id, conditionMessage(e)), call. = FALSE)
          return(NULL)
        }
      )
      
      return(parsed)
    }
    
    # error handling
    last_error_text <- paste("HTTP", status, raw_txt)
    
    if (status %in% c(408, 409, 429, 500, 502, 503, 504) && attempt < max_retries) {
      Sys.sleep(min(2^(attempt - 1), 30))
      next
    } else {
      writeLines(last_error_text, failfile, useBytes = TRUE)
      return(NULL)
    }
  }
  
  writeLines(last_error_text %||% "Unknown API error", failfile, useBytes = TRUE)
  NULL
}

# -------------------------------------




# 5) Update DF 

# inserts answers of one batch into the table
update_dataframe_with_json <- function(df, response_list) {
  if (is.null(response_list) || length(response_list) == 0) return(df)
  
  for (paper in response_list) {
    rec <- trimws(as.character(paper$RecordNumber %||% ""))
    doi <- trimws(as.character(paper$DOI %||% ""))
    
    mask <- rep(FALSE, nrow(df))
    if (nzchar(rec)) {
      mask <- trimws(as.character(df$RecordNumber)) == rec
    } else if (nzchar(doi)) {
      mask <- trimws(as.character(df$DOI)) == doi
    } else {
      next
    }
    
    if (!any(mask)) next
    
    df$causal_question_answer[mask]        <- paper$causal_question_answer %||% NA_character_
    df$causal_question_evidence[mask]      <- paper$causal_question_evidence %||% NA_character_
    df$causal_question_justification[mask] <- paper$causal_question_justification %||% NA_character_
    
    df$medical_question_answer[mask]        <- paper$medical_question_answer %||% NA_character_
    df$medical_question_evidence[mask]      <- paper$medical_question_evidence %||% NA_character_
    df$medical_question_justification[mask] <- paper$medical_question_justification %||% NA_character_
    
    df$effect_estimate_answer[mask]        <- paper$effect_estimate_answer %||% NA_character_
    df$effect_estimate_evidence[mask]      <- paper$effect_estimate_evidence %||% NA_character_
    df$effect_estimate_justification[mask] <- paper$effect_estimate_justification %||% NA_character_
    
    df$data_source_answer[mask]        <- paper$data_source_answer %||% NA_character_
    df$data_source_evidence[mask]      <- paper$data_source_evidence %||% NA_character_
    df$data_source_justification[mask] <- paper$data_source_justification %||% NA_character_
    
    df$screening_decision[mask] <- paper$screening_decision %||% NA_character_
  }
  
  df
}

# -------------------------------------




# 6) Runner

# whole process to execute in screening_pipeline_gpt.R

run_programm <- function(test,
                         abstract_path,
                         instructions_path,
                         result_path,
                         k = 1,
                         run_dir = ".",
                         model) {
  
  # folder management
  
  run_dir <- ensure_dir(run_dir)
  logs_dir   <- ensure_dir(file.path(run_dir, "logs"))
  errors_dir <- ensure_dir(file.path(run_dir, "errors"))
  ensure_dir(file.path(run_dir, "faulty_json"))
  
  df <- preprocessing(abstract_path)
  
  # counting abstracts
  cat("nrow(df) =", nrow(df), "\n")
  cat("Unique RecordNumbers =", length(unique(df$RecordNumber)), "\n")
  
  instructions <- paste(readLines(instructions_path, encoding = "UTF-8", warn = FALSE), collapse = "\n")
  
  # test run
  if (test) {
    subset <- df[seq_len(min(k, nrow(df))), , drop = FALSE]
    abstracts_text <- build_batch_text(subset)
    prompt <- paste(instructions, abstracts_text, sep = "\n\n")
    
    n_predict_batch <- predict_for_batch(nrow(subset))
    
    cat(sprintf("Batch %d/%d gestartet\n", 1, 1))
    flush.console()
    
    response <- tryCatch(
      call_gpt(
        prompt = prompt,
        run_dir = run_dir,
        batch_id = 1,
        model = model,
        n_predict = n_predict_batch
      ),
      error = function(e) {
        cat(sprintf("Batch %d/%d FEHLER: %s\n", 1, 1, conditionMessage(e)))
        flush.console()
        return(NULL)
      }
    )
    
    failfile <- file.path(errors_dir, "b001_fail.log")
    
    if (!is.null(response)) {
      df <- update_dataframe_with_json(df, response)
      cat(sprintf("Batch %d/%d OK\n", 1, 1))
    } else {
      if (file.exists(failfile)) {
        fail_msg <- paste(readLines(failfile, warn = FALSE), collapse = " | ")
        cat(sprintf("Batch %d/%d FEHLER: %s\n", 1, 1, fail_msg))
      } else {
        cat(sprintf("Batch %d/%d FEHLER: unbekannt\n", 1, 1))
      }
    }
    flush.console()
    
    df_out <- df %>% select(-Abstract)
    write.csv(df_out, result_path, row.names = FALSE, fileEncoding = "UTF-8")
    return(invisible(df_out))
  }
  
  
  # Real run
  
  num_prompts <- ceiling(nrow(df) / k)
  dir.create(dirname(result_path), recursive = TRUE, showWarnings = FALSE)
  
  # going through all batches of abstracts
  for (i in seq_len(num_prompts)) {
    idx_start <- (i - 1) * k + 1
    idx_end   <- min(i * k, nrow(df))
    subset <- df[idx_start:idx_end, , drop = FALSE]
    
    abstracts_text <- build_batch_text(subset)
    prompt <- paste(instructions, abstracts_text, sep = "\n\n")
    
    cat(sprintf("Batch %d/%d gestartet\n", i, num_prompts))
    flush.console()
    
    n_predict_batch <- predict_for_batch(nrow(subset))
    
    # get answer from gpt
    response <- tryCatch(
      call_gpt(
        prompt = prompt,
        run_dir = run_dir,
        batch_id = i,
        model = model,
        n_predict = n_predict_batch
      ),
      error = function(e) {
        cat(sprintf("Batch %d/%d FEHLER: %s\n", i, num_prompts, conditionMessage(e)))
        flush.console()
        return(NULL)
      }
    )
    
    # error handling
    failfile <- file.path(errors_dir, sprintf("b%03d_fail.log", i))
    
    if (!is.null(response)) {
      df <- update_dataframe_with_json(df, response)
      cat(sprintf("Batch %d/%d OK (%d Abstracts)\n", i, num_prompts, nrow(subset)))
    } else {
      if (file.exists(failfile)) {
        fail_msg <- paste(readLines(failfile, warn = FALSE), collapse = " | ")
        cat(sprintf("Batch %d/%d FEHLER: %s\n", i, num_prompts, fail_msg))
      } else {
        cat(sprintf("Batch %d/%d FEHLER: unbekannt\n", i, num_prompts))
      }
    }
    flush.console()
    
    # saving results
    df_out <- df %>% select(-Abstract)
    write.csv(df_out, result_path, row.names = FALSE, fileEncoding = "UTF-8")
  }
  
  invisible(df %>% select(-Abstract))
}
