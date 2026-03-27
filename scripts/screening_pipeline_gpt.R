# screening_pipeline_gpt.R

# Execute this entire file to screen abstracts.txt in the input folder
# First: Set OPENAI_API_KEY in .Renviron



# Configurations 

project_dir <- "R:/austausch/Erdmann/gpt_screening"
abstract_file <- "abstracts_test.txt"
instruction_file <- "instructions_screening.txt"

model <- "gpt-5-mini"
k <- 1

# --------------------------------------------



# preparations

readRenviron(file.path(project_dir, ".Renviron"))

scripts_dir  <- file.path(project_dir, "scripts")
inputs_dir   <- file.path(project_dir, "inputs")
outputs_dir  <- file.path(project_dir, "outputs")

timestamp <- format(Sys.time(), "%Y%m%d_%H%M%S")

run_dir <- file.path(
  outputs_dir,
  paste0("outputs_openai_", timestamp)
)

dir.create(run_dir, recursive = TRUE, showWarnings = FALSE)
dir.create(file.path(run_dir, "logs"), recursive = TRUE, showWarnings = FALSE)
dir.create(file.path(run_dir, "errors"), recursive = TRUE, showWarnings = FALSE)
dir.create(file.path(run_dir, "faulty_json"), recursive = TRUE, showWarnings = FALSE)

source(file.path(scripts_dir, "screening_functions_gpt.R"))

abstracts_path <- file.path(inputs_dir, abstract_file)
instructions_path <- file.path(inputs_dir, instruction_file)

result_path <- file.path(run_dir, "results.csv")


# only for test cases
# default: FALSE
test <- FALSE





# Run

run_programm(
  test = test,
  abstract_path = abstracts_path,
  instructions_path = instructions_path,
  result_path = result_path,
  k = k,
  run_dir = run_dir,
  model = model
)
