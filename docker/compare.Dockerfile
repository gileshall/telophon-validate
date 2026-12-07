# The comparison of telophon against stock TelSeq.
#   docker build -f docker/compare.Dockerfile -t compare .   (or docker/publish.sh)
FROM python:3.12-slim-bookworm
RUN pip install --no-cache-dir \
    numpy==2.3.5 pandas==2.3.3 pyarrow==22.0.0 scipy==1.16.3 matplotlib==3.10.7
COPY tools/compare_telseq.py /opt/telophon-validate/tools/compare_telseq.py
RUN python /opt/telophon-validate/tools/compare_telseq.py --help > /dev/null
