#!/bin/bash
# Usage: ./generate.sh myapp myapp.example.com myimage:latest 80
#### Usage: ./generate.sh myapp /srv/myk3s/myapp myapp.example.com myimage:latest 80

APP_NAME=$1
#HOST_PATH=$2
DOMAIN=$2
IMAGE=$3
PORT=$4

[[ -d "apps" ]] || { echo "Directory apps does not exist!"; exit 1; }

mkdir -p apps/$APP_NAME

for file in template/*.yaml; do
  basename=$(basename $file)
  sed \
    -e "s/{{APP_NAME}}/$APP_NAME/g" \
    -e "s|{{HOST_PATH}}|$HOST_PATH|g" \
    -e "s/{{DOMAIN}}/$DOMAIN/g" \
    -e "s|{{IMAGE}}|$IMAGE|g" \
    -e "s/{{PORT}}/$PORT/g" \
    $file > apps/$APP_NAME/$basename
done

echo "Generated manifests for $APP_NAME in apps/$APP_NAME/"

