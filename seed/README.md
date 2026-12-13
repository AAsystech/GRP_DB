# Owner-provided reference export

These seven CSV files are the owner-approved initial reference-data source from the Neon development database. The row counts and SHA-256 values in `manifest.json` were measured from the supplied files; no independent claim is made about data freshness or government policy. The initially supplied directory contained neither a README nor manifest; these documents record the observed files without rewriting them.

`org_units.csv` contains 118,133 uniquely identified rows, including 148 empty local-body names. Repeated codes and their separate parent links are retained. The two source phone-code fields include a leading apostrophe; the reference load retains the supplied value. The input is an export, not a list of authorized application users or role grants. Neither role names nor user types grant privileges. Countries in the source mark India active and service-enabled and the United States active but not service-enabled.

The geography file contains villages but no `CITY` records. On 2026-12-13 the owner approved allowing a village as the required rural settlement, with its type shown as village. Do not relabel villages as cities or invent names. The supplied 148 unnamed local bodies remain unnamed; selection labels explicitly identify them by database record ID. See the implementation record for actual validation evidence.
