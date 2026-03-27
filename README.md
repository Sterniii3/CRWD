This is a documentation of the code for screening abstracts with GPT5.


The used models are gpt-5-mini and gpt-5 with the following configurations:
"-c", 16384		(max context token per batch, generous)
"-n", 12000		(max output token per batch, generous)
--temp, 0		(purely deterministic)
--no-display-prompt	(prompt is not displayed)
--no-perf		(performance stats are not displayed)
-no-conv		(no conversation, plain completion)
-st			(single turn, stops after one answer)
(these can be found in the "call_gpt" function in "screening_functions.R")


File structure:

.Renviron

scripts/
  screening_pipeline.R
  screening_functions.R

inputs/
  abstracts.txt
  screening_instructions.txt

outputs/
  <to be filled>



Before first usage:
Set OpenAI API key in the .Renviron file



Files:


scripts/screening_pipeline.R:
From here the screening process is startet. Execute the whole file.

Configurations:
project_dir <- <directory of project>
abstract_file <- <filename of abstract file> (in input folder)
instruction_file <- <filename of instructions file> (in input folder)
model <- "gpt-5-mini" or "gpt-5"
k <- <number of abstracts per batch> (works best with 1)



scripts/screening_functions.R:
Contains all functions relevant for the screening process


inputs/screening_instructions.txt
Prompt for LLM including json output format.

inputs/abstracts.txt
Contains all abstracts to be screened, separated by two blank lines.


outputs/<exp_output_folder_name>/
Contains all produced outputs

outputs/<exp_output_folder_name>/logs/pipeline.out
Outcome of each batch

outputs/<exp_output_folder_name>/faulty_json/
Contains the LLM outputs that failed to convert to json

outputs/<exp_output_folder_name>/results.csv
Screening results, download and open in Excel
