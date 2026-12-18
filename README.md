# De novo design of a KRAS G12D pMHC-specific binder

The full write-up is in [poster.pdf](poster.pdf).

## The idea

KRAS is a gene that drives cell growth. It is mutated in about 9 out of 10 pancreatic cancers. The most common mutation is **G12D**, and no approved drug targets it.

Cells display short fragments of their own proteins on their surface, held in a groove of a protein called HLA-A. A fragment together with the HLA-A holding it is called a **pMHC**. A cancer cell with KRAS G12D displays the mutant fragment. A protein that binds only the mutant pMHC, and not the normal one, could therefore single out cancer cells.

The catch is that the mutation changes a single amino acid (glycine to aspartic acid), and the new side chain points down into the groove. Seen from outside, the mutant and normal pMHC look almost the same.

## The challenge

This project is based on [Challenge 05: KRAS G12D pMHC](https://proteinbase.com/competitions/anthropic-adaptyv-2026/challenges/pmhc) of the Anthropic × Adaptyv Protein Design Competition. The challenge asks for a new protein, 10–250 amino acids long, that:

1. binds the KRAS G12D fragment held by HLA-A\*11:01,
2. does not bind the normal fragment, and
3. does not bind HLA-A\*11:01 with no fragment in it.

## What we did

1. **Generate:** RFD4-Proteina, an AI model that designs new proteins, created 850 candidate binders aimed at the mutated residue.
2. **Filter:** OpenFold3 predicted how each design binds. We kept only designs predicted to meet all three goals of the challenge. Two designs, A and B, passed.
3. **Check:** AlphaFold 3 predicted both designs again, independently. Design B never bound the fragment and was dropped.
4. **Dock:** HADDOCK docked Design A to the mutant and the normal pMHC to compare how strongly it binds each.
5. **Relax:** energy minimisation (Damietta / OpenMM) tested whether the mutant side chain can move out of the groove.

## Results

- **Design A** (a 66-amino-acid protein made of two helices) bound in the intended position in 5 of 5 AlphaFold 3 runs.
- It bound the normal pMHC as well as the mutant one (HADDOCK scores of −127.1 and −125.8, where lower is better). It is **not specific** to G12D.
- After energy minimisation, the mutant side chain turned outward toward the binder. Docking improved to −137.0, with new hydrogen bonds and salt bridges.

**Bottom line:** we did not get a G12D-specific binder. The minimised structure exposes the mutation, though, and the next round of design could target that pose.

## What's in the repo

| Path | Contents |
|---|---|
| `data/cif/` | Input structures: HLA-A with the normal or the G12D KRAS fragment (from PDB 7OW5 and 7OW6), and HLA-A with no fragment |
| `workflow/rfd4/rfd4.ipynb` | Runs RFD4-Proteina to generate designs |
| `workflow/rfd4/rfd4_analysis.ipynb` | Filters the designs and picks the best |
| `workflow/rfd4/*.yaml` | Design settings for each run |
| `data/designs/designs.csv` | Scores for all 850 designs |
| `data/designs/peptide_binder_*/` | The 4 best designs with their predicted structures. Design A is `peptide_binder_172`, and B is `peptide_binder_283` |

AlphaFold 3, HADDOCK and Damietta were run on their web servers, so those steps are not in the code.

## Setup

Requires Linux (x86_64) and an NVIDIA GPU. The script creates a local environment with RFD4-Proteina and the other dependencies, and registers a Jupyter kernel:

```bash
./setup.sh
```

To also download OpenFold3, which the filtering step needs (about 5 GB, requires Apptainer), run `./setup.sh --with-of3`. Run `./setup.sh --help` for all options.
